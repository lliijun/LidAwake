import Foundation
import LidAwakeCore
import LidAwakeSystem

/// 同步请求的结果容器（避免跨线程的数据竞争）。
private final class ResponseBox {
    var value: HelperResponse?
}

/// 与特权助手的本地 socket 客户端。只发固定格式的请求，不执行任何外部命令。
///
/// 回调（onResponse / onDisconnect）在后台队列触发，调用方需要自己切到主线程。
final class HelperClient {
    private let socketPath: String
    private let lock = NSLock()
    private let callbackQueue = DispatchQueue(label: "lidawake.client.callback")
    private var fd: Int32 = -1
    private var buffer = Data()
    private var nextID = 1
    private var pendingSync: [Int: (HelperResponse?) -> Void] = [:]

    /// 收到响应（服务器推送或请求应答）。
    var onResponse: ((HelperResponse) -> Void)?
    /// 连接断开。
    var onDisconnect: (() -> Void)?

    init(socketPath: String = HelperPaths.socketPath) {
        self.socketPath = socketPath
    }

    var isConnected: Bool {
        lock.lock()
        defer { lock.unlock() }
        return fd >= 0
    }

    @discardableResult
    func connect() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if fd >= 0 { return true }
        let client = socket(AF_UNIX, SOCK_STREAM, 0)
        guard client >= 0 else { return false }
        configureSocket(client)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            guard let base = raw.baseAddress else { return }
            let destination = base.assumingMemoryBound(to: CChar.self)
            _ = strlcpy(destination, socketPath, 104)
        }
        let result = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.connect(client, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            Darwin.close(client)
            return false
        }
        fd = client
        buffer = Data()
        Thread.detachNewThread { [weak self] in self?.readLoop() }
        return true
    }

    @discardableResult
    func send(_ request: HelperRequest) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard fd >= 0 else { return false }
        guard var payload = try? HelperProtocol.encodeRequest(request) else { return false }
        payload.append(0x0A)
        return writeAll(payload, to: fd)
    }

    /// 同步请求：等待指定编号的响应。
    ///
    /// 响应在读取线程上送达，不会与主线程互相等待，因此从主线程调用也不会死锁；
    /// 等待有明确上限，超时返回 nil。
    func requestSync(_ request: HelperRequest, timeout: TimeInterval) -> HelperResponse? {
        let box = ResponseBox()
        let semaphore = DispatchSemaphore(value: 0)
        lock.lock()
        pendingSync[request.id] = { response in
            box.value = response
            semaphore.signal()
        }
        lock.unlock()
        defer {
            lock.lock()
            pendingSync.removeValue(forKey: request.id)
            lock.unlock()
        }
        guard send(request) else { return nil }
        if semaphore.wait(timeout: .now() + timeout) == .timedOut { return nil }
        return box.value
    }

    func disconnect() {
        lock.lock()
        let handle = fd
        fd = -1
        lock.unlock()
        if handle >= 0 { Darwin.close(handle) }
    }

    private func readLoop() {
        while true {
            lock.lock()
            let handle = fd
            lock.unlock()
            guard handle >= 0 else { break }

            var chunk = [UInt8](repeating: 0, count: 4096)
            let count = chunk.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                return read(handle, base.assumingMemoryBound(to: UInt8.self), 4096)
            }
            if count < 0 {
                // 接收超时不是断开，继续等待。
                if errno == EAGAIN || errno == EWOULDBLOCK { continue }
                break
            }
            if count == 0 { break }

            lock.lock()
            buffer.append(contentsOf: chunk[0..<count])
            var lines: [Data] = []
            while let line = HelperProtocol.nextLine(in: &buffer) {
                if !line.isEmpty { lines.append(line) }
            }
            lock.unlock()

            for line in lines {
                handleLine(line)
            }
        }
        lock.lock()
        let wasConnected = fd >= 0
        fd = -1
        lock.unlock()
        if wasConnected {
            callbackQueue.async { [weak self] in self?.onDisconnect?() }
        }
    }

    private func handleLine(_ line: Data) {
        guard let response = try? HelperProtocol.decodeResponse(line) else { return }
        if let id = response.id {
            lock.lock()
            let handler = pendingSync.removeValue(forKey: id)
            lock.unlock()
            if let handler {
                handler(response)
                return
            }
        }
        callbackQueue.async { [weak self] in self?.onResponse?(response) }
    }

    /// 忽略 SIGPIPE（对端断开时写操作不应杀死进程），并设置接收超时。
    private func configureSocket(_ handle: Int32) {
        var on: Int32 = 1
        setsockopt(handle, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(handle, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    private func writeAll(_ payload: Data, to handle: Int32) -> Bool {
        payload.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var offset = 0
            while offset < raw.count {
                let written = write(handle, base.advanced(by: offset).assumingMemoryBound(to: UInt8.self), raw.count - offset)
                if written <= 0 { return false }
                offset += written
            }
            return true
        }
    }
}
