import Foundation
import LidAwakeCore

/// 助手需要跨重启保存的少量状态。
public struct HelperPersistedState: Codable, Equatable, Sendable {
    public var threshold: Int
    public var mode: OperatingMode
    public var timerDeadline: Date?

    public init(threshold: Int = PolicyConfig.defaultLowBatteryThreshold,
                mode: OperatingMode = .off,
                timerDeadline: Date? = nil) {
        self.threshold = threshold
        self.mode = mode
        self.timerDeadline = timerDeadline
    }
}

public protocol HelperStateStoring: AnyObject {
    func load() -> HelperPersistedState?
    func save(_ state: HelperPersistedState) throws
}

public final class FileHelperStateStore: HelperStateStoring {
    private let url: URL
    private let fileManager: FileManager
    private let lock = NSLock()

    public init(url: URL, fileManager: FileManager = .default) {
        self.url = url
        self.fileManager = fileManager
    }

    public func load() -> HelperPersistedState? {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(HelperPersistedState.self, from: data)
    }

    public func save(_ state: HelperPersistedState) throws {
        lock.lock()
        defer { lock.unlock() }
        let directory = url.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: directory.path) {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(state).write(to: url, options: .atomic)
    }
}
