import Foundation

public enum HelperError: LocalizedError, Equatable {
    case malformedMessage(String)
    case invalidArgument(String)
    case unsupportedCommand(String)

    public var errorDescription: String? {
        switch self {
        case .malformedMessage(let detail): return "消息格式错误：\(detail)"
        case .invalidArgument(let detail): return "参数无效：\(detail)"
        case .unsupportedCommand(let name): return "不支持的命令：\(name)"
        }
    }
}

/// 助手支持的固定命令集合。新增命令必须显式登记，不接受任意字符串。
public enum HelperCommand: String, Codable, Sendable, Equatable {
    case ping
    case status
    case setMode
    case startTimer
    case cancelTimer
    case setThreshold
    case restore
    /// 强制把系统睡眠恢复为默认值（disablesleep 0），用于清理历史版本的遗留改动。
    case restoreToDefault
    case shutdown
}

/// 可接受任意字符串的 CodingKey，用于枚举 JSON 里的全部字段。
struct AnyCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int?

    init?(stringValue: String) {
        self.stringValue = stringValue
        self.intValue = nil
    }

    init?(intValue: Int) {
        self.stringValue = String(intValue)
        self.intValue = intValue
    }
}

/// 客户端 -> 助手的一次请求。
public struct HelperRequest: Sendable, Equatable, Codable {
    public var id: Int
    public var command: HelperCommand
    public var mode: OperatingMode?
    public var minutes: Int?
    public var threshold: Int?

    public init(id: Int,
                command: HelperCommand,
                mode: OperatingMode? = nil,
                minutes: Int? = nil,
                threshold: Int? = nil) {
        self.id = id
        self.command = command
        self.mode = mode
        self.minutes = minutes
        self.threshold = threshold
    }

    private enum CodingKeys: String, CodingKey {
        case id, command, mode, minutes, threshold
    }

    /// 严格解码：拒绝未知字段，避免"参数藏字段"的滥用。
    ///
    /// 注意：必须用可接受任意字符串的 CodingKey 来枚举字段；
    /// 用枚举型 CodingKey 时 allKeys 只会返回已知字段，未知字段会被静默忽略。
    public init(from decoder: Decoder) throws {
        let raw = try decoder.container(keyedBy: AnyCodingKey.self)
        let allowed: Set<String> = ["id", "command", "mode", "minutes", "threshold"]
        for key in raw.allKeys where !allowed.contains(key.stringValue) {
            throw DecodingError.dataCorruptedError(forKey: key,
                                                   in: raw,
                                                   debugDescription: "未知字段 \(key.stringValue)")
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        command = try container.decode(HelperCommand.self, forKey: .command)
        mode = try container.decodeIfPresent(OperatingMode.self, forKey: .mode)
        minutes = try container.decodeIfPresent(Int.self, forKey: .minutes)
        threshold = try container.decodeIfPresent(Int.self, forKey: .threshold)
    }

    /// 命令相关的参数校验。
    public func validate() throws {
        switch command {
        case .ping, .status, .cancelTimer, .restore, .restoreToDefault, .shutdown:
            break
        case .setMode:
            guard let mode else {
                throw HelperError.invalidArgument("setMode 缺少 mode")
            }
            if mode == .timed {
                throw HelperError.invalidArgument("请使用 startTimer 设置定时常醒")
            }
        case .startTimer:
            guard let minutes else {
                throw HelperError.invalidArgument("startTimer 缺少 minutes")
            }
            guard (1...1440).contains(minutes) else {
                throw HelperError.invalidArgument("minutes 必须在 1...1440 之间")
            }
        case .setThreshold:
            guard let threshold else {
                throw HelperError.invalidArgument("setThreshold 缺少 threshold")
            }
            guard PolicyConfig.lowBatteryThresholdRange.contains(threshold) else {
                throw HelperError.invalidArgument("threshold 必须在 \(PolicyConfig.lowBatteryThresholdRange.lowerBound)...\(PolicyConfig.lowBatteryThresholdRange.upperBound) 之间")
            }
        }
    }
}

/// 助手 -> 客户端的状态快照。
public struct HelperStatus: Sendable, Equatable, Codable {
    public var powerSource: PowerSource
    public var batteryPercent: Int?
    public var isCharging: Bool?
    public var lidClosed: Bool
    public var externalDisplayCount: Int
    public var systemSleepDisabled: Bool
    /// 本程序当前是否真的停用了系统睡眠。
    public var keepAwake: Bool
    public var mode: OperatingMode
    public var reason: AwakeReason
    /// 本次常醒开始的时刻。
    public var startedAt: Date?
    public var threshold: Int
    public var timerDeadline: Date?
    /// 用户选择的定时时长（分钟）。
    public var timerMinutes: Int?
    public var lastError: String?
    public var pendingRestore: Bool
    public var helperVersion: String

    public init(powerSource: PowerSource,
                batteryPercent: Int?,
                isCharging: Bool?,
                lidClosed: Bool,
                externalDisplayCount: Int,
                systemSleepDisabled: Bool,
                keepAwake: Bool,
                mode: OperatingMode,
                reason: AwakeReason,
                startedAt: Date?,
                threshold: Int,
                timerDeadline: Date?,
                timerMinutes: Int?,
                lastError: String?,
                pendingRestore: Bool,
                helperVersion: String) {
        self.powerSource = powerSource
        self.batteryPercent = batteryPercent
        self.isCharging = isCharging
        self.lidClosed = lidClosed
        self.externalDisplayCount = externalDisplayCount
        self.systemSleepDisabled = systemSleepDisabled
        self.keepAwake = keepAwake
        self.mode = mode
        self.reason = reason
        self.startedAt = startedAt
        self.threshold = threshold
        self.timerDeadline = timerDeadline
        self.timerMinutes = timerMinutes
        self.lastError = lastError
        self.pendingRestore = pendingRestore
        self.helperVersion = helperVersion
    }
}

/// 助手的响应。id 为 nil 表示服务器主动推送的状态更新。
public struct HelperResponse: Sendable, Equatable, Codable {
    public var id: Int?
    public var ok: Bool
    public var error: String?
    public var status: HelperStatus?

    public init(id: Int?, ok: Bool, error: String? = nil, status: HelperStatus? = nil) {
        self.id = id
        self.ok = ok
        self.error = error
        self.status = status
    }
}

/// 助手的线路协议：一行一个 JSON 对象。
public enum HelperProtocol {
    public static func encodeRequest(_ request: HelperRequest) throws -> Data {
        try encoder().encode(request)
    }

    public static func decodeRequest(_ data: Data) throws -> HelperRequest {
        let request: HelperRequest
        do {
            request = try decoder().decode(HelperRequest.self, from: data)
        } catch {
            throw HelperError.malformedMessage(String(describing: error))
        }
        try request.validate()
        return request
    }

    public static func encodeResponse(_ response: HelperResponse) throws -> Data {
        try encoder().encode(response)
    }

    public static func decodeResponse(_ data: Data) throws -> HelperResponse {
        do {
            return try decoder().decode(HelperResponse.self, from: data)
        } catch {
            throw HelperError.malformedMessage(String(describing: error))
        }
    }

    /// 尽力从无法解析的消息里取出请求编号，方便客户端把错误对应到请求。
    public static func peekRequestID(_ data: Data) -> Int? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return object["id"] as? Int
    }

    /// 按行切分缓冲区，返回完整的一帧（不含换行符）。
    public static func nextLine(in buffer: inout Data) -> Data? {
        guard let index = buffer.firstIndex(of: 0x0A) else { return nil }
        let line = buffer[buffer.startIndex..<index]
        buffer.removeSubrange(buffer.startIndex...index)
        return Data(line)
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
