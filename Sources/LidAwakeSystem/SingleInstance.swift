import Foundation
import Darwin

/// 单实例相关的共享路径。
///
/// 放在用户 Application Support 下，**与应用的安装路径无关**：
/// 不同路径的副本（换机拷贝、旧版残留）用的是同一把锁，因此只会有一个图标。
public enum InstancePaths {
    public static var sharedDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("LidAwake", isDirectory: true)
    }

    public static var lockURL: URL {
        sharedDirectory.appendingPathComponent("instance.lock")
    }
}

public enum InstanceLockError: Error, Equatable {
    case cannotOpen(path: String, code: Int32)
    /// 已经有另一个实例持锁。
    case alreadyRunning
}

/// 单实例锁：flock 排他锁。进程退出时由系统自动释放，崩溃不会留下死锁。
public final class InstanceLock {
    private var descriptor: Int32 = -1

    public init(fileURL: URL) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let handle = open(fileURL.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard handle >= 0 else {
            throw InstanceLockError.cannotOpen(path: fileURL.path, code: errno)
        }
        if flock(handle, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            close(handle)
            if code == EWOULDBLOCK {
                throw InstanceLockError.alreadyRunning
            }
            throw InstanceLockError.cannotOpen(path: fileURL.path, code: code)
        }
        descriptor = handle
    }

    /// 主动释放锁（正常情况下不需要，进程退出会自动释放）。
    public func release() {
        guard descriptor >= 0 else { return }
        flock(descriptor, LOCK_UN)
        close(descriptor)
        descriptor = -1
    }

    deinit {
        release()
    }
}

/// 重复实例与主实例之间的"把我显示出来"握手。
///
/// 用一个文件当信标而不是 socket：主实例本来就有 1 秒心跳，顺手检查一次就够了；
/// 不占端口，也不依赖应用包路径。
public struct ActivationRequestStore: Equatable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public var requestURL: URL {
        directory.appendingPathComponent("activate.request")
    }

    /// 重复实例调用：请求正在运行的实例恢复图标并给出可见入口。
    public func requestActivation() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let payload = "\(ProcessInfo.processInfo.processIdentifier)\n\(Date().timeIntervalSince1970)"
        try? payload.write(to: requestURL, atomically: true, encoding: .utf8)
    }

    /// 主实例调用：取走请求（并删除），返回 true 表示需要把自己显示出来。
    public func consumeActivationRequest() -> Bool {
        guard FileManager.default.fileExists(atPath: requestURL.path) else { return false }
        do {
            try FileManager.default.removeItem(at: requestURL)
            return true
        } catch {
            return false
        }
    }
}

public enum InstanceRole: Equatable {
    /// 唯一实例：拥有状态栏图标与助手连接。
    case primary
    /// 重复实例：不建图标、不连助手、不触发恢复睡眠。
    case duplicate
}

/// 单实例租约：持有者才是主实例，租约本身保证锁活到进程结束。
public final class InstanceLease {
    public let role: InstanceRole
    private let lock: InstanceLock?

    public init(role: InstanceRole, lock: InstanceLock?) {
        self.role = role
        self.lock = lock
    }

    deinit {
        lock?.release()
    }
}

/// 这次启动该干什么。
public enum InstanceDecision {
    /// 正常启动。租约必须一直持有，锁才有效。
    case run(InstanceLease)
    /// 已经有实例在跑：本次直接退出（并且已经请求主实例显示自己）。
    case exitDuplicate
    /// 锁不可用：绝不能放行第二个主实例，调用方必须退出。
    case abort(String)
}

public enum SingleInstance {
    /// 争取成为唯一实例。
    ///
    /// 已经有实例在跑时返回 .exitDuplicate，并顺手发出"显示我"的请求；
    /// 锁本身出问题（例如目录权限）时返回 .abort——宁可起不来，也不能出现两个主实例。
    public static func decide(lockURL: URL, activation: ActivationRequestStore) -> InstanceDecision {
        do {
            let lock = try InstanceLock(fileURL: lockURL)
            return .run(InstanceLease(role: .primary, lock: lock))
        } catch InstanceLockError.alreadyRunning {
            activation.requestActivation()
            return .exitDuplicate
        } catch {
            return .abort(String(describing: error))
        }
    }
}
