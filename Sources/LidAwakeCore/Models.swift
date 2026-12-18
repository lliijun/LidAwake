import Foundation

/// 供电来源。unknown 只表示"读取失败或无法判定"，不用于表示"台式机没有电池"。
public enum PowerSource: String, Codable, Sendable, Equatable {
    case ac
    case battery
    case unknown

    public var displayName: String {
        switch self {
        case .ac: return "交流电"
        case .battery: return "电池供电"
        case .unknown: return "供电状态未知"
        }
    }
}

/// 常醒模式。
public enum OperatingMode: String, Codable, Sendable, Equatable {
    case off
    case auto
    case manual
    case timed

    public var displayName: String {
        switch self {
        case .off: return "已关闭"
        case .auto: return "自动模式（仅接电）"
        case .manual: return "手动常醒"
        case .timed: return "定时常醒"
        }
    }
}

/// 禁用睡眠的作用范围：仅交流电，或所有供电方式。
public enum SleepScope: String, Codable, Sendable, Equatable {
    case acOnly
    case anySource
}

/// 一次电源与显示状态的快照。
public struct PowerSnapshot: Sendable, Equatable {
    public var source: PowerSource
    /// 电池百分比；nil 表示读不到。
    public var batteryPercent: Int?
    /// 是否正在充电；nil 表示读不到。
    public var isCharging: Bool?
    /// 上盖是否关闭。
    public var lidClosed: Bool
    /// 系统整体睡眠是否已被停用（可能被本程序，也可能被别的工具设置）。
    public var systemSleepDisabled: Bool
    /// 当前在线的外接显示器数量。
    public var externalDisplayCount: Int

    public init(source: PowerSource,
                batteryPercent: Int? = nil,
                isCharging: Bool? = nil,
                lidClosed: Bool = false,
                systemSleepDisabled: Bool = false,
                externalDisplayCount: Int = 0) {
        self.source = source
        self.batteryPercent = batteryPercent
        self.isCharging = isCharging
        self.lidClosed = lidClosed
        self.systemSleepDisabled = systemSleepDisabled
        self.externalDisplayCount = externalDisplayCount
    }

    public static let unknown = PowerSnapshot(source: .unknown)
}

/// 用户期望的常醒请求。
public enum AwakeRequest: Sendable, Equatable {
    case none
    /// 自动模式：只有接电时才保持常醒。
    case auto
    /// 手动常醒：一直保持，直到用户关闭。
    case manual
    /// 定时常醒：到期自动恢复。
    case timed(minutes: Int, until: Date)

    public var mode: OperatingMode {
        switch self {
        case .none: return .off
        case .auto: return .auto
        case .manual: return .manual
        case .timed: return .timed
        }
    }

    public var timerDeadline: Date? {
        if case .timed(_, let until) = self { return until }
        return nil
    }

    /// 用户当初选择的定时时长（分钟），用于菜单如实勾选。
    public var timerMinutes: Int? {
        if case .timed(let minutes, _) = self { return minutes }
        return nil
    }
}

/// 常醒状态的原因，用于菜单展示与状态机。
public enum AwakeReason: Codable, Sendable, Equatable {
    case idle
    case autoOnAC
    case manual
    case timed(remaining: TimeInterval)
    case powerUnplugged
    case lowBattery(percent: Int?, threshold: Int)
    case powerUnknown
    case timerExpired
    case restoreFailed(String)

    public var displayName: String {
        switch self {
        case .idle:
            return "未开启常醒"
        case .autoOnAC:
            return "已接电，自动模式保持合盖不睡"
        case .manual:
            return "手动常醒"
        case .timed(let remaining):
            return "定时常醒，剩余 \(DurationText.format(remaining))"
        case .powerUnplugged:
            return "已拔掉电源，已释放系统睡眠（重新接电后只有自动模式会自动恢复）"
        case .lowBattery(let percent, let threshold):
            let text = percent.map { "\($0)%" } ?? "未知"
            return "接电但未在充电，电量 \(text) 低于保护阈值 \(threshold)%，已释放系统睡眠"
        case .powerUnknown:
            return "无法确认供电状态，按安全策略释放了系统睡眠"
        case .timerExpired:
            return "定时常醒已到期，已恢复系统睡眠"
        case .restoreFailed(let message):
            return "恢复系统睡眠失败：\(message)"
        }
    }

    /// 原因是否表示"电源状态导致的释放"（拔电、供电未知、低电量保护）。
    public var isPowerLoss: Bool {
        switch self {
        case .lowBattery, .powerUnknown, .powerUnplugged: return true
        default: return false
        }
    }

    /// 原因是否表示"电源保护触发的释放"。
    public var isPowerProtection: Bool {
        switch self {
        case .lowBattery, .powerUnknown, .powerUnplugged: return true
        default: return false
        }
    }
}
