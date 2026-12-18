import Foundation
import LidAwakeCore
import LidAwakeSystem

/// 特权助手服务端。
///
/// 安全边界：
/// - 只接受固定命令集合（见 HelperCommand），没有任何"执行任意字符串"的接口；
/// - 只调用固定可执行文件 /usr/bin/pmset 与固定参数，不经过 shell；
/// - 只接受控制台用户或 root 的连接；
/// - 只在"本连接启用了常醒"时，连接断开才恢复系统睡眠。
///
/// 依赖全部通过初始化注入，便于用假实现做无副作用的集成测试。
public final class HelperServer {
    public struct Options {
        public var socketPath: String = HelperPaths.socketPath
        public var statePath: String = HelperPaths.stateFilePath
        public var snapshotPath: String = HelperPaths.snapshotFilePath
        public var version: String = HelperVersion.current
        /// 电源轮询间隔（秒）。
        public var pollInterval: TimeInterval = 1.0

        public init() {}
    }

    private let options: Options
    private let queue = DispatchQueue(label: "lidawake.helper.state")
    /// 单独的发包队列：客户端读得慢也不会阻塞状态机（拔电释放必须及时）。
    private let sendQueue = DispatchQueue(label: "lidawake.helper.send")
    private let stateStore: HelperStateStoring
    private let controller: SleepControlling
    private let snapshotStore: SleepSnapshotStore
    private let snapshotProvider: () -> PowerSnapshot

    private var listenFD: Int32 = -1
    private var nextClientID = 1
    private var sessions: [Int: (fd: Int32, session: HelperSession)] = [:]
    private var coordinator: AwakeCoordinator!
    private var powerTimer: DispatchSourceTimer?
    private var signalSources: [DispatchSourceSignal] = []
    private var running = true
    /// 上一次已发布的状态；状态没变化时不重复推送。
    private var lastPublishedState: CoordinatorState?
    /// 上一次落盘的内容。
    private var lastPersistedState: HelperPersistedState?

    public init(options: Options,
                controller: SleepControlling,
                snapshotStore: SleepSnapshotStore,
                snapshotProvider: @escaping () -> PowerSnapshot,
                stateStore: HelperStateStoring) {
        self.options = options
        self.controller = controller
        self.snapshotStore = snapshotStore
        self.snapshotProvider = snapshotProvider
        self.stateStore = stateStore

        self.coordinator = AwakeCoordinator(controller: controller,
                                            snapshotProvider: snapshotProvider,
                                            clock: { Date() })
        self.coordinator.onStateChange = { [weak self] state in
            guard let self else { return }
            let changed = self.lastPublishedState != state
            self.lastPublishedState = state
            // 只有需要持久化的内容变化时才落盘（避免每秒重复写盘）。
            if self.lastPersistedState != HelperServer.persistedContent(of: state) {
                self.lastPersistedState = HelperServer.persistedContent(of: state)
                self.persist(state)
            }
            if changed {
                self.broadcastStatus()
            }
        }
    }

    /// 启动服务：恢复遗留改动 → 创建 socket → 开始轮询与接受连接。
    @discardableResult
    public func start() -> Bool {
        restoreLeftoverIfNeeded()
        guard let fd = createSocket() else { return false }
        listenFD = fd
        installSignalHandling()
        startPowerPolling()
        let thread = Thread { [weak self] in self?.acceptLoop() }
        thread.stackSize = 512 * 1024
        thread.start()
        return true
    }

    /// 阻塞直到服务停止（生产环境由 launchd 管理生命周期）。
    public func serve() {
        while running {
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    /// 停止服务（测试与卸载使用）。
    public func stop() {
        running = false
        if listenFD >= 0 {
            close(listenFD)
            listenFD = -1
        }
        powerTimer?.cancel()
        powerTimer = nil
    }

    /// 上次异常退出（崩溃、掉电、强制结束）留下的改动，在这里自我修复。
    private func restoreLeftoverIfNeeded() {
        guard snapshotStore.load() != nil else { return }
        do {
            try controller.setKeepAwake(false, scope: .anySource)
            log("已恢复上次异常退出前的系统睡眠设置")
        } catch {
            log("恢复遗留设置失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Socket

    private func createSocket() -> Int32? {
        let path = options.socketPath
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            guard let base = raw.baseAddress else { return }
            let destination = base.assumingMemoryBound(to: CChar.self)
            _ = strlcpy(destination, path, 104)
        }
        let bindResult = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                bind(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            log("无法绑定 socket \(path)：\(String(cString: strerror(errno)))（路径长度不能超过 104 字节）")
            close(fd)
            return nil
        }
        chmod(path, 0o666)
        guard listen(fd, 8) == 0 else {
            log("无法监听 socket \(path)：\(String(cString: strerror(errno)))")
            close(fd)
            return nil
        }
        return fd
    }

    private func acceptLoop() {
        while running {
            let client = accept(listenFD, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                break
            }
            configureSocket(client)
            guard isPermittedPeer(client) else {
                close(client)
                continue
            }
            let id = nextClientID
            nextClientID += 1
            let session = HelperSession(coordinator: coordinator,
                                         statusFactory: { [weak self] state, snapshot in
                                             self?.makeStatus(state, snapshot)
                                             ?? HelperStatus(powerSource: .unknown,
                                                             batteryPercent: nil,
                                                             isCharging: nil,
                                                             lidClosed: false,
                                                             externalDisplayCount: 0,
                                                             systemSleepDisabled: false,
                                                             keepAwake: state.effectiveKeepAwake,
                                                             mode: state.request.mode,
                                                             reason: state.effectiveReason,
                                                             startedAt: state.startedAt,
                                                             threshold: state.config.lowBatteryThreshold,
                                                             timerDeadline: state.timerDeadline,
                                                             timerMinutes: state.timerMinutes,
                                                             lastError: state.lastError,
                                                             pendingRestore: state.pendingRestore,
                                                             helperVersion: HelperVersion.current)
                                         })
            queue.sync { sessions[id] = (fd: client, session: session) }
            Thread.detachNewThread { [weak self] in
                self?.readLoop(client: client, id: id)
            }
        }
    }

    private func readLoop(client: Int32, id: Int) {
        var buffer = Data()
        while running {
            var chunk = [UInt8](repeating: 0, count: 4096)
            let count = chunk.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                return read(client, base.assumingMemoryBound(to: UInt8.self), 4096)
            }
            if count <= 0 { break }
            buffer.append(contentsOf: chunk[0..<count])
            while let line = HelperProtocol.nextLine(in: &buffer) {
                if line.isEmpty { continue }
                queue.sync {
                    guard let entry = self.sessions[id] else { return }
                    let response = entry.session.handle(line: line)
                    self.send(response, to: entry.fd)
                }
            }
        }
        queue.sync {
            if let entry = self.sessions.removeValue(forKey: id) {
                // 只有启用方断开才恢复系统睡眠（崩溃恢复），普通的状态查询断开无副作用。
                entry.session.handleDisconnect()
            }
        }
        close(client)
    }

    /// 忽略 SIGPIPE（对端断开时写操作不应杀死进程），并设置发送超时，
    /// 避免一个不读数据的客户端把写操作永久卡住。
    private func configureSocket(_ fd: Int32) {
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    private func isPermittedPeer(_ fd: Int32) -> Bool {
        var cred = xucred()
        var len = socklen_t(MemoryLayout<xucred>.size)
        let result = withUnsafeMutablePointer(to: &cred) { pointer -> Int32 in
            getsockopt(fd, lidSOLLocal, lidLocalPeerCred, pointer, &len)
        }
        guard result == 0 else { return false }
        if cred.cr_uid == 0 { return true }
        return consoleUserUID() == cred.cr_uid
    }

    private func consoleUserUID() -> uid_t? {
        var info = stat()
        guard stat("/dev/console", &info) == 0 else { return nil }
        return info.st_uid
    }

    // MARK: - 状态

    private func makeStatus(_ state: CoordinatorState, _ snapshot: PowerSnapshot) -> HelperStatus {
        HelperStatus(powerSource: snapshot.source,
                     batteryPercent: snapshot.batteryPercent,
                     isCharging: snapshot.isCharging,
                     lidClosed: snapshot.lidClosed,
                     externalDisplayCount: snapshot.externalDisplayCount,
                     systemSleepDisabled: snapshot.systemSleepDisabled,
                     keepAwake: state.effectiveKeepAwake,
                     mode: state.request.mode,
                     reason: state.effectiveReason,
                     startedAt: state.startedAt,
                     threshold: state.config.lowBatteryThreshold,
                     timerDeadline: state.timerDeadline,
                     timerMinutes: state.timerMinutes,
                     lastError: state.lastError,
                     pendingRestore: state.pendingRestore,
                     helperVersion: options.version)
    }

    private func currentStatus() -> HelperStatus {
        makeStatus(coordinator.state, snapshotProvider())
    }

    private func broadcastStatus() {
        let response = HelperResponse(id: nil, ok: true, status: currentStatus())
        for entry in sessions.values {
            send(response, to: entry.fd)
        }
    }

    private func send(_ response: HelperResponse, to fd: Int32) {
        guard var payload = try? HelperProtocol.encodeResponse(response) else { return }
        payload.append(0x0A)
        // 在独立队列里写：即使客户端不读，最长也只阻塞发送队列，不会卡住状态机。
        sendQueue.async { [weak self] in
            self?.writeAll(payload, to: fd)
        }
    }

    private func writeAll(_ payload: Data, to fd: Int32) {
        payload.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let written = write(fd, base.advanced(by: offset).assumingMemoryBound(to: UInt8.self), raw.count - offset)
                if written <= 0 { break }
                offset += written
            }
        }
    }

    private static func persistedContent(of state: CoordinatorState) -> HelperPersistedState {
        HelperPersistedState(threshold: state.config.lowBatteryThreshold,
                             mode: state.request.mode,
                             timerDeadline: state.timerDeadline)
    }

    private func persist(_ state: CoordinatorState) {
        let persisted = HelperPersistedState(threshold: state.config.lowBatteryThreshold,
                                             mode: state.request.mode,
                                             timerDeadline: state.timerDeadline)
        try? stateStore.save(persisted)
    }

    // MARK: - 定时与信号

    private func startPowerPolling() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(200),
                       repeating: .milliseconds(Int(options.pollInterval * 1000)))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.coordinator.tick()
        }
        timer.resume()
        powerTimer = timer
    }

    private func installSignalHandling() {
        for number in [SIGTERM, SIGINT] {
            let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
            source.setEventHandler { [weak self] in
                guard let self else { return }
                self.coordinator.forceRestore()
                self.persist(self.coordinator.state)
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    private func log(_ message: String) {
        FileHandle.standardError.write(Data("合盖常醒助手：\(message)\n".utf8))
    }
}

/// <sys/un.h> 中的 SOL_LOCAL 与 LOCAL_PEERCRED（Darwin 未导出到 Swift）。
private let lidSOLLocal: Int32 = 0
private let lidLocalPeerCred: Int32 = 0x001
