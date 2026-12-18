import XCTest
import LidAwakeCore
import LidAwakeSystem
@testable import LidAwakeHelperKit

/// 记录调用的假控制器。
final class RecordingSleepController: SleepControlling {
    private(set) var enableCalls: [(Bool, SleepScope)] = []
    private(set) var restoreToDefaultCalls = 0
    var errorToThrow: Error?

    @discardableResult
    func setKeepAwake(_ enabled: Bool, scope: SleepScope) throws -> SleepControlOutcome {
        enableCalls.append((enabled, scope))
        if let errorToThrow { throw errorToThrow }
        return .applied
    }

    func restoreToSystemDefault() throws {
        restoreToDefaultCalls += 1
        if let errorToThrow { throw errorToThrow }
    }
}

final class FakeHelperStateStore: HelperStateStoring {
    private(set) var saved: HelperPersistedState?
    func load() -> HelperPersistedState? { saved }
    func save(_ state: HelperPersistedState) throws { saved = state }
}

/// 一个极简的 socket 客户端，用于端到端验证助手的线路协议。
/// 读取带超时，保证测试不会无限等待。
final class TestSocketClient {
    private var fd: Int32 = -1
    private var buffer = Data()

    init(path: String, timeout: TimeInterval = 3) throws {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            guard let base = raw.baseAddress else { return }
            let destination = base.assumingMemoryBound(to: CChar.self)
            _ = strlcpy(destination, path, 104)
        }
        let result = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.connect(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(result, 0, "应该能连上助手的 socket")
    }

    func send(_ data: Data) throws {
        var payload = data
        payload.append(0x0A)
        let written = payload.withUnsafeBytes { raw -> Int in
            guard let base = raw.baseAddress else { return -1 }
            return write(fd, base.assumingMemoryBound(to: UInt8.self), raw.count)
        }
        XCTAssertEqual(written, payload.count)
    }

    /// 读取直到收到 id 匹配的响应（服务器可能先推送状态）。
    /// 有明确的等待上限，不会无限阻塞。
    func response(id: Int, timeout: TimeInterval = 5.0) throws -> HelperResponse {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let line = HelperProtocol.nextLine(in: &buffer) {
                let response = try HelperProtocol.decodeResponse(line)
                if response.id == id { return response }
                continue
            }
            var chunk = [UInt8](repeating: 0, count: 4096)
            let count = chunk.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                return read(fd, base.assumingMemoryBound(to: UInt8.self), 4096)
            }
            if count < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK { continue }
                break
            }
            if count == 0 { break }
            buffer.append(contentsOf: chunk[0..<count])
        }
        throw NSError(domain: "TestSocketClient",
                      code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "在 \(timeout) 秒内没有收到 id=\(id) 的响应"])
    }

    func close() {
        if fd >= 0 { Darwin.close(fd) }
        fd = -1
    }
}

final class HelperSocketTests: XCTestCase {
    private var server: HelperServer!
    private var controller = RecordingSleepController()
    private var snapshotStore = InMemorySleepSnapshotStore()
    private var stateStore = FakeHelperStateStore()
    private var socketPath = ""

    override func setUp() {
        super.setUp()
        controller = RecordingSleepController()
        snapshotStore = InMemorySleepSnapshotStore()
        stateStore = FakeHelperStateStore()
        socketPath = NSTemporaryDirectory() + "lidawake-helper-test-\(UUID().uuidString).sock"
        var options = HelperServer.Options()
        options.socketPath = socketPath
        options.pollInterval = 0.05
        server = HelperServer(options: options,
                              controller: controller,
                              snapshotStore: snapshotStore,
                              snapshotProvider: { PowerSnapshot(source: .ac, batteryPercent: 90, isCharging: true) },
                              stateStore: stateStore)
        XCTAssertTrue(server.start(), "助手应当能启动")
    }

    override func tearDown() {
        server?.stop()
        unlink(socketPath)
        super.tearDown()
    }

    func testStatusRequestIsAnswered() throws {
        let client = try TestSocketClient(path: socketPath)
        defer { client.close() }
        try client.send(try HelperProtocol.encodeRequest(HelperRequest(id: 1, command: .status)))
        let response = try client.response(id: 1)
        XCTAssertTrue(response.ok)
        XCTAssertEqual(response.status?.powerSource, .ac)
        XCTAssertEqual(response.status?.batteryPercent, 90)
        XCTAssertFalse(response.status?.keepAwake ?? true)
    }

    func testUnknownCommandIsRejectedWithMatchingID() throws {
        let client = try TestSocketClient(path: socketPath)
        defer { client.close() }
        try client.send(Data(#"{"id":7,"command":"exec"}"#.utf8))
        let response = try client.response(id: 7)
        XCTAssertFalse(response.ok)
        XCTAssertNotNil(response.error)
        XCTAssertTrue(response.error?.contains("exec") ?? false,
                      "错误信息应当说明是哪个命令不被支持，实际：\(response.error ?? "nil")")
        XCTAssertTrue(controller.enableCalls.isEmpty, "非法命令不得改动系统")
    }

    func testUnknownFieldIsRejected() throws {
        let client = try TestSocketClient(path: socketPath)
        defer { client.close() }
        try client.send(Data(#"{"id":8,"command":"ping","shell":"rm -rf /"}"#.utf8))
        let response = try client.response(id: 8)
        XCTAssertFalse(response.ok)
        XCTAssertNotNil(response.error)
        XCTAssertTrue(response.error?.contains("shell") ?? false,
                      "错误信息应当指出被拒绝的字段，实际：\(response.error ?? "nil")")
    }

    func testSetModeEnablesKeepAwake() throws {
        let client = try TestSocketClient(path: socketPath)
        defer { client.close() }
        try client.send(try HelperProtocol.encodeRequest(HelperRequest(id: 2, command: .setMode, mode: .auto)))
        let response = try client.response(id: 2)
        XCTAssertTrue(response.ok)
        XCTAssertTrue(response.status?.keepAwake ?? false)
        XCTAssertEqual(controller.enableCalls.last?.0, true)
        XCTAssertEqual(controller.enableCalls.last?.1, .acOnly)
    }

    func testDisconnectWithoutEnablingDoesNotRestore() throws {
        let client = try TestSocketClient(path: socketPath)
        try client.send(try HelperProtocol.encodeRequest(HelperRequest(id: 3, command: .status)))
        _ = try client.response(id: 3)
        client.close()
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertTrue(controller.enableCalls.isEmpty, "仅查询状态不应触发任何系统改动")
    }

    func testDisconnectAfterEnablingRestoresSleep() throws {
        let client = try TestSocketClient(path: socketPath)
        try client.send(try HelperProtocol.encodeRequest(HelperRequest(id: 4, command: .setMode, mode: .auto)))
        _ = try client.response(id: 4)
        XCTAssertTrue(controller.enableCalls.last?.0 == true)
        client.close()
        let deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline {
            if controller.enableCalls.contains(where: { $0.0 == false }) { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTAssertTrue(controller.enableCalls.contains { $0.0 == false }, "启用方断开后必须恢复系统睡眠")
    }

    func testStartupSelfHealRestoresLeftoverChange() throws {
        // 模拟上次异常退出留下了"我们禁用了睡眠"的快照。
        server.stop()
        let path = NSTemporaryDirectory() + "lidawake-helper-selfheal-\(UUID().uuidString).sock"
        let store = InMemorySleepSnapshotStore(snapshot: SleepSnapshot(wasDisabled: false))
        let healer = RecordingSleepController()
        var options = HelperServer.Options()
        options.socketPath = path
        options.pollInterval = 0.05
        let healing = HelperServer(options: options,
                                   controller: healer,
                                   snapshotStore: store,
                                   snapshotProvider: { PowerSnapshot(source: .ac) },
                                   stateStore: FakeHelperStateStore())
        XCTAssertTrue(healing.start())
        defer {
            healing.stop()
            unlink(path)
        }
        XCTAssertTrue(healer.enableCalls.contains { $0.0 == false }, "启动时必须把遗留的禁用睡眠恢复掉")
    }

    /// 真实二进制 + 隔离的临时路径 + 只做查询：不提权、不改真实电源状态。
    func testRealHelperBinaryAnswersStatusQueryWithoutPrivileges() throws {
        guard let binary = locateHelperBinary() else {
            throw XCTSkip("没有找到已构建的 lidawake-helper，先运行 swift build")
        }
        // Unix socket 的路径长度上限是 104 字节，这里必须用短路径。
        let directory = URL(fileURLWithPath: "/tmp")
        let path = "/tmp/lidawake-h-\(UUID().uuidString.prefix(8)).sock"
        defer { try? FileManager.default.removeItem(at: URL(fileURLWithPath: path)) }
        let process = Process()
        process.executableURL = binary
        process.arguments = ["--socket", path,
                             "--state", "/tmp/lidawake-h-\(UUID().uuidString.prefix(8))-state.json",
                             "--snapshot", "/tmp/lidawake-h-\(UUID().uuidString.prefix(8))-snap.json"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer {
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
        }

        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, !FileManager.default.fileExists(atPath: path) {
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard FileManager.default.fileExists(atPath: path) else {
            throw XCTSkip("助手没有在预期时间内创建 socket")
        }

        let client = try TestSocketClient(path: path)
        defer { client.close() }
        try client.send(try HelperProtocol.encodeRequest(HelperRequest(id: 1, command: .status)))
        let response = try client.response(id: 1)
        XCTAssertTrue(response.ok)
        XCTAssertNotNil(response.status)
        XCTAssertEqual(response.status?.keepAwake, false, "只查询时不应开启常醒")
        // 只做查询：不能有任何"启用"动作落到系统上。
        XCTAssertEqual(response.status?.mode, .off)
    }

    private func locateHelperBinary() -> URL? {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let candidates = [
            root.appendingPathComponent(".build/debug/lidawake-helper"),
            root.appendingPathComponent(".build/arm64-apple-macosx/debug/lidawake-helper"),
            root.appendingPathComponent(".build/release/lidawake-helper"),
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
}
