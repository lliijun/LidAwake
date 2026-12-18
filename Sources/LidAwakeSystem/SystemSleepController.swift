import Foundation
import LidAwakeCore

/// 接管前的系统睡眠状态快照。用于"只恢复我们改过的部分"。
public struct SleepSnapshot: Codable, Equatable, Sendable {
    /// 接管之前系统整体的 SleepDisabled 值。
    public var wasDisabled: Bool
    public var savedAt: Date

    public init(wasDisabled: Bool, savedAt: Date = Date()) {
        self.wasDisabled = wasDisabled
        self.savedAt = savedAt
    }
}

public protocol SleepSnapshotStore: AnyObject {
    func load() -> SleepSnapshot?
    func save(_ snapshot: SleepSnapshot) throws
    func clear() throws
}

/// 以 JSON 文件保存快照（root 所有，位于 /var/db）。
public final class FileSleepSnapshotStore: SleepSnapshotStore {
    private let url: URL
    private let fileManager: FileManager
    private let lock = NSLock()

    public init(url: URL, fileManager: FileManager = .default) {
        self.url = url
        self.fileManager = fileManager
    }

    public func load() -> SleepSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(SleepSnapshot.self, from: data)
    }

    public func save(_ snapshot: SleepSnapshot) throws {
        lock.lock()
        defer { lock.unlock() }
        let directory = url.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: directory.path) {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(snapshot)
        try data.write(to: url, options: .atomic)
    }

    public func clear() throws {
        lock.lock()
        defer { lock.unlock() }
        if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
    }
}

/// 内存实现，供测试使用。
public final class InMemorySleepSnapshotStore: SleepSnapshotStore {
    private var snapshot: SleepSnapshot?
    public init(snapshot: SleepSnapshot? = nil) {
        self.snapshot = snapshot
    }

    public func load() -> SleepSnapshot? { snapshot }
    public func save(_ snapshot: SleepSnapshot) throws { self.snapshot = snapshot }
    public func clear() throws { snapshot = nil }
}

/// 通过固定参数的 pmset 启用/恢复系统睡眠。
///
/// 关键约定：
/// - 启用前必须能读到系统当前的睡眠状态，读不到就拒绝改动（否则无法原样恢复）；
/// - 没有快照就代表本程序没有留下任何改动，此时"恢复"不会碰系统；
/// - 恢复必须验证成功才清快照，失败保留快照以便重试。
public final class SystemSleepController: SleepControlling {
    private let runner: CommandRunning
    private let store: SleepSnapshotStore
    private let sleepDisabledReader: () -> Bool?
    private let pmsetPath: String
    private let lock = NSLock()

    public init(runner: CommandRunning,
                store: SleepSnapshotStore,
                sleepDisabledReader: @escaping () -> Bool?,
                pmsetPath: String = "/usr/bin/pmset") {
        self.runner = runner
        self.store = store
        self.sleepDisabledReader = sleepDisabledReader
        self.pmsetPath = pmsetPath
    }

    @discardableResult
    public func setKeepAwake(_ enabled: Bool, scope: SleepScope) throws -> SleepControlOutcome {
        lock.lock()
        defer { lock.unlock() }
        if enabled {
            if store.load() == nil {
                // 读不到原来的状态就不能保证原样恢复，因此不改动系统。
                guard let wasDisabled = sleepDisabledReader() else {
                    throw SleepCommandError.verificationFailed("无法读取系统当前的睡眠状态，为保证能原样恢复，本次没有改动系统设置")
                }
                try store.save(SleepSnapshot(wasDisabled: wasDisabled))
            }
            switch scope {
            case .acOnly:
                try runner.run(executable: pmsetPath, arguments: ["-c", "disablesleep", "1"])
            case .anySource:
                try runner.run(executable: pmsetPath, arguments: ["-a", "disablesleep", "1"])
            }
            // 读不到实际状态不得当作成功：必须确认真实生效。
            guard let current = sleepDisabledReader() else {
                throw SleepCommandError.verificationFailed("无法确认系统睡眠状态（读取失败），本次设置未生效")
            }
            guard current else {
                throw SleepCommandError.verificationFailed("macOS 未报告睡眠已被停用")
            }
            return .applied
        }

        // 关闭：只有本程序确实留有改动时才动系统。
        guard let snapshot = store.load() else {
            return .nothingToRestore
        }
        let value = snapshot.wasDisabled ? "1" : "0"
        try runner.run(executable: pmsetPath, arguments: ["-a", "disablesleep", value])
        // 验证成功后才清快照；失败保留快照，等待重试。
        guard let current = sleepDisabledReader() else {
            throw SleepCommandError.verificationFailed("无法确认系统睡眠状态，快照已保留，稍后会自动重试")
        }
        guard current == snapshot.wasDisabled else {
            throw SleepCommandError.verificationFailed("macOS 未报告预期的睡眠状态")
        }
        try store.clear()
        return .applied
    }

    /// 强制恢复为系统默认值：disablesleep 0（不受接管前快照影响）。
    public func restoreToSystemDefault() throws {
        lock.lock()
        defer { lock.unlock() }
        try runner.run(executable: pmsetPath, arguments: ["-a", "disablesleep", "0"])
        guard let current = sleepDisabledReader() else {
            throw SleepCommandError.verificationFailed("无法确认系统睡眠状态（读取失败），恢复未生效")
        }
        guard !current else {
            throw SleepCommandError.verificationFailed("macOS 未报告睡眠已恢复")
        }
        try store.clear()
    }
}
