import Foundation
import LidAwakeCore

/// 常醒会话记录（用户级文件）。
///
/// 纠偏会让助手重置 startedAt，这里保存"这一次常醒"真正的开始时刻，
/// 让菜单与 --check 报告的持续时长保持一致。
struct AwakeSessionRecord: Codable, Equatable {
    var mode: OperatingMode
    var startedAt: Date
    var timerMinutes: Int?

    init(mode: OperatingMode, startedAt: Date, timerMinutes: Int? = nil) {
        self.mode = mode
        self.startedAt = startedAt
        self.timerMinutes = timerMinutes
    }
}

/// 会话记录的读写（用户级目录，不涉及系统设置）。
final class AwakeSessionFile {
    static let shared = AwakeSessionFile()

    private let url: URL?

    init(fileManager: FileManager = .default) {
        if let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            url = base.appendingPathComponent("LidAwake/session.json")
        } else {
            url = nil
        }
    }

    func load() -> AwakeSessionRecord? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(AwakeSessionRecord.self, from: data)
    }

    func save(_ record: AwakeSessionRecord) {
        guard let url else { return }
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(record) else { return }
        try? data.write(to: url, options: .atomic)
    }

    func clear() {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

/// 用现有助手协议（restore / setMode / startTimer）实现纠偏。
final class HelperKeepAwakeDriver: KeepAwakeRecoveryDriver {
    private let client: HelperClient
    private let timeout: TimeInterval
    private var nextID = 90_000

    init(client: HelperClient, timeout: TimeInterval = 5) {
        self.client = client
        self.timeout = timeout
    }

    func releaseTakeover() throws -> HelperStatus {
        try request(HelperRequest(id: makeID(), command: .restore))
    }

    func takeOver(mode: OperatingMode, timerMinutes: Int?) throws -> HelperStatus {
        if mode == .timed {
            let minutes = max(1, timerMinutes ?? 1)
            return try request(HelperRequest(id: makeID(), command: .startTimer, minutes: minutes))
        }
        return try request(HelperRequest(id: makeID(), command: .setMode, mode: mode))
    }

    private func makeID() -> Int {
        nextID += 1
        return nextID
    }

    private func request(_ request: HelperRequest) throws -> HelperStatus {
        guard let response = client.requestSync(request, timeout: timeout) else {
            throw KeepAwakeRecoveryError.noResponse
        }
        guard response.ok else {
            throw KeepAwakeRecoveryError.helperRejected(response.error ?? "未知错误")
        }
        guard let status = response.status else {
            throw KeepAwakeRecoveryError.missingStatus
        }
        return status
    }
}
