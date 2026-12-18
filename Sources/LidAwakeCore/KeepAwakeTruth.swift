import Foundation

/// 常醒是否"真的生效"的判定结果。
public enum KeepAwakeHealth: String, Sendable, Equatable {
    /// 程序没有要求常醒（系统实际被停用也可能是别的工具做的，不认领）。
    case inactive
    /// 要求常醒，而且系统睡眠确实已被停用。
    case effective
    /// 要求常醒，但系统睡眠实际未被停用，正在自动恢复。
    case mismatch
    /// 要求常醒，但系统睡眠实际未被停用，而且自动恢复已经失败。
    case mismatchFailed
    /// 读不到系统实际睡眠状态，无法判定。
    case unverifiable

    /// 是否真的停用了系统睡眠。
    public var isEffective: Bool { self == .effective }

    /// 是否需要（继续）自动纠偏。
    public var needsRecovery: Bool { self == .mismatch || self == .mismatchFailed }
}

/// 把"助手声称的状态"与"系统实际状态"合成出来的真实状态。
public struct KeepAwakeTruth: Sendable, Equatable {
    /// 助手声称本程序正在保持常醒。
    public var claimedKeepAwake: Bool
    /// 系统实际是否被停用睡眠；nil 表示读不到。
    public var actualSleepDisabled: Bool?
    public var health: KeepAwakeHealth
    /// 面向用户的真实说明（失败原因 / 正在恢复）。
    public var message: String?

    public init(claimedKeepAwake: Bool,
                actualSleepDisabled: Bool?,
                health: KeepAwakeHealth,
                message: String? = nil) {
        self.claimedKeepAwake = claimedKeepAwake
        self.actualSleepDisabled = actualSleepDisabled
        self.health = health
        self.message = message
    }

    /// 真实生效：只有这样才可以对外显示"常醒中"。
    public var isEffective: Bool { health.isEffective }
}

/// 由助手状态与系统实际值合成真实状态。
public enum KeepAwakeTruthBuilder {
    public static func build(status: HelperStatus?,
                             actualSleepDisabled: Bool?,
                             recovering: Bool = false,
                             recoveryError: String? = nil) -> KeepAwakeTruth {
        let claimed = status?.keepAwake ?? false
        let actual = actualSleepDisabled

        // 助手声称接管且系统确实停用了睡眠：真的生效。
        if claimed, actual == true {
            return KeepAwakeTruth(claimedKeepAwake: true,
                                  actualSleepDisabled: true,
                                  health: .effective)
        }
        // 纠偏失败：必须如实报"常醒未生效 / 恢复失败"，
        // 即使助手此刻已经变成"未常醒"（释放成功、接管失败），也不能退回"未常醒"并丢掉错误。
        if let recoveryError {
            return KeepAwakeTruth(claimedKeepAwake: claimed,
                                  actualSleepDisabled: actual,
                                  health: .mismatchFailed,
                                  message: recoveryError)
        }
        if !claimed {
            // 接管尚未完成：正在恢复，不得显示成正常的"未常醒"。
            if recovering {
                return KeepAwakeTruth(claimedKeepAwake: false,
                                      actualSleepDisabled: actual,
                                      health: .mismatch,
                                      message: "重新接管尚未完成，正在自动恢复")
            }
            var message: String?
            if status?.pendingRestore == true {
                message = status?.lastError ?? "需要恢复系统睡眠"
            }
            return KeepAwakeTruth(claimedKeepAwake: false,
                                  actualSleepDisabled: actual,
                                  health: .inactive,
                                  message: message)
        }
        switch actual {
        case .some(true):
            return KeepAwakeTruth(claimedKeepAwake: true,
                                  actualSleepDisabled: true,
                                  health: .effective)
        case .some(false):
            let message = recovering ? "系统睡眠被外部复位，正在自动恢复" : "系统睡眠被外部复位，等待自动恢复"
            return KeepAwakeTruth(claimedKeepAwake: true,
                                  actualSleepDisabled: false,
                                  health: .mismatch,
                                  message: message)
        case .none:
            return KeepAwakeTruth(claimedKeepAwake: true,
                                  actualSleepDisabled: nil,
                                  health: .unverifiable,
                                  message: "无法读取系统睡眠状态，无法确认常醒是否生效")
        }
    }
}

/// 纠偏过程中可能出现的错误。
public enum KeepAwakeRecoveryError: LocalizedError, Equatable {
    case noResponse
    case helperRejected(String)
    case missingStatus
    case verificationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noResponse: return "没有收到特权助手的回应"
        case .helperRejected(let message): return "特权助手拒绝了操作：\(message)"
        case .missingStatus: return "特权助手的回应里没有状态"
        case .verificationFailed(let message): return message
        }
    }
}

/// 纠偏时用到的助手操作。
///
/// 只用现有协议（restore / setMode / startTimer）实现，因此对已安装的 2.0.1 助手同样有效。
public protocol KeepAwakeRecoveryDriver: AnyObject {
    /// 释放当前接管：把系统睡眠恢复成"本程序接管前"的状态。
    func releaseTakeover() throws -> HelperStatus
    /// 重新接管：按给定模式重新下发（定时模式用剩余分钟数）。
    func takeOver(mode: OperatingMode, timerMinutes: Int?) throws -> HelperStatus
}

/// 一次纠偏的结果。
public struct KeepAwakeRecoveryResult: Sendable, Equatable {
    /// 释放阶段的助手状态（释放阶段就失败时为 nil）。
    public var releaseStatus: HelperStatus?
    /// 重新接管成功后的助手状态。
    public var takeOverStatus: HelperStatus?
    /// 失败原因（成功时为 nil）。
    public var error: String?

    public init(releaseStatus: HelperStatus?, takeOverStatus: HelperStatus?, error: String?) {
        self.releaseStatus = releaseStatus
        self.takeOverStatus = takeOverStatus
        self.error = error
    }

    /// 是否成功重新接管。
    public var succeeded: Bool { takeOverStatus != nil && error == nil }
}

/// 纠偏动作：先释放、再重新接管。
///
/// 助手只在"自己认为需要改动系统"时才会写 pmset，所以单纯重复 setMode 不会重新下发；
/// 先释放再接管可以让助手一定重新下发，并且沿用"只恢复我们改过的部分"的语义：
/// wasDisabled=true 时退出后仍然保持睡眠停用，程序从未接管时也不会去动别人的设置。
public enum KeepAwakeRecovery {
    public static func perform(driver: KeepAwakeRecoveryDriver,
                               mode: OperatingMode,
                               timerMinutes: Int?) -> KeepAwakeRecoveryResult {
        let releaseStatus: HelperStatus
        do {
            releaseStatus = try driver.releaseTakeover()
        } catch {
            return KeepAwakeRecoveryResult(releaseStatus: nil,
                                           takeOverStatus: nil,
                                           error: error.localizedDescription)
        }
        do {
            let status = try driver.takeOver(mode: mode, timerMinutes: timerMinutes)
            return KeepAwakeRecoveryResult(releaseStatus: releaseStatus,
                                           takeOverStatus: status,
                                           error: nil)
        } catch {
            // 释放成功但重新接管失败：把释放阶段的状态一并带回，
            // 界面必须显示"恢复失败"，并且继续按目标有界重试。
            return KeepAwakeRecoveryResult(releaseStatus: releaseStatus,
                                           takeOverStatus: nil,
                                           error: error.localizedDescription)
        }
    }
}

/// 纠偏后的验证结果。
public enum KeepAwakeVerification: Sendable, Equatable {
    /// 确认生效。
    case succeeded
    /// 失败，并带明确原因。
    case failed(String)
}

/// 纠偏后的验证：只认主程序本地读到的真实值。
///
/// 任务书第 5 条：启用、验证、纠偏时任何一次实际睡眠状态读取返回 nil 都不得当作成功，
/// 即使助手报告已停用，也必须算失败、给出明确错误，并保留目标继续有界重试。
public enum KeepAwakeRecoveryVerifier {
    public static func verify(localSleepDisabled: Bool?) -> KeepAwakeVerification {
        guard let localSleepDisabled else {
            return .failed("无法确认系统睡眠状态（读取失败），已保留接管并会重试")
        }
        return localSleepDisabled
            ? .succeeded
            : .failed("重新下发后系统仍报告睡眠可用，常醒没有生效")
    }
}

/// 纠偏决策：把"助手状态 + 纠偏目标 + 系统实际值"翻译成下一步动作。
public enum KeepAwakeRecoveryPlanner {
    /// 纠偏目标：一旦开始就必须记住，直到成功或被取消。
    public struct Target: Sendable, Equatable {
        /// 目标模式。
        public var mode: OperatingMode
        /// 定时模式的原始截止时刻（纠偏不得把它延后）。
        public var deadline: Date?

        public init(mode: OperatingMode, deadline: Date? = nil) {
            self.mode = mode
            self.deadline = deadline
        }

        /// 距离原截止时刻还剩多少分钟（向下取整，绝不把定时延后）。
        /// 返回 0 表示不能重新开定时（已经到期，或剩余不足 1 分钟）。
        public func remainingMinutes(now: Date) -> Int? {
            KeepAwakeRecoveryPlanner.remainingMinutes(mode: mode, deadline: deadline, now: now)
        }
    }

    public enum Action: Sendable, Equatable {
        /// 不需要动作。
        case none
        /// 还没到下一次重试的时间。
        case wait(until: Date)
        /// 执行一次纠偏。
        case recover(mode: OperatingMode, timerMinutes: Int?)
        /// 目标已取消（条件不再允许常醒）。
        case cancel
        /// 纠偏已完成：目标与重试状态都可以清空。
        case recovered
    }

    /// - Parameters:
    ///   - status: 助手当前状态。
    ///   - target: 已记住的纠偏目标；为空表示还没有开始纠偏。
    ///   - actualSleepDisabled: 系统实际睡眠状态；nil 表示读不到。
    ///   - policyAllows: 当前供电与低电量策略是否允许常醒。
    /// 距离截止时刻还剩多少分钟。
    ///
    /// 向下取整，绝不把定时延后；剩余不足 1 分钟时返回 0，
    /// 表示不要重新开一个更长的定时（由原截止时刻自然到期释放）。
    public static func remainingMinutes(mode: OperatingMode, deadline: Date?, now: Date) -> Int? {
        guard mode == .timed else { return nil }
        guard let deadline else { return 1 }
        let remaining = deadline.timeIntervalSince(now)
        if remaining < 60 { return 0 }
        return Int((remaining / 60).rounded(.down))
    }

    public static func action(status: HelperStatus?,
                              target: Target?,
                              actualSleepDisabled: Bool?,
                              policyAllows: Bool,
                              now: Date,
                              corrector: KeepAwakeCorrector) -> Action {
        let helperClaimed = status?.keepAwake ?? false
        // 只有"助手确实在接管"且"系统确实停用了睡眠"才算恢复成功——
        // 与真实状态的判定口径保持一致。
        if helperClaimed, actualSleepDisabled == true {
            return target == nil ? .none : .recovered
        }
        guard policyAllows else { return .cancel }

        if let target {
            // 助手尚未重新接管：即使实际值是 true（例如接管前 wasDisabled=true），
            // 也必须继续按目标有界重试接管，不能当成已经恢复。
            let plan = corrector.planRecovery(intendsKeepAwake: true,
                                             policyAllowsKeepAwake: true,
                                             now: now)
            return recoverAction(mode: target.mode,
                                 deadline: target.deadline,
                                 now: now,
                                 plan: plan)
        }

        guard helperClaimed, let status else { return .none }
        let plan = corrector.plan(claimedKeepAwake: true,
                                  actualSleepDisabled: actualSleepDisabled,
                                  policyAllowsKeepAwake: true,
                                  now: now)
        return recoverAction(mode: status.mode,
                             deadline: status.timerDeadline,
                             now: now,
                             plan: plan)
    }

    /// 把纠偏器的决策翻译成动作，并算出接管时该用的定时分钟数。
    private static func recoverAction(mode: OperatingMode,
                                      deadline: Date?,
                                      now: Date,
                                      plan: KeepAwakeCorrector.Plan) -> Action {
        switch plan {
        case .none:
            return .none
        case .wait(let until):
            return .wait(until: until)
        case .recover:
            let minutes = remainingMinutes(mode: mode, deadline: deadline, now: now)
            if mode == .timed, minutes == 0 {
                // 已经到期或不足 1 分钟：不能重新开一个更长的定时。
                return .cancel
            }
            return .recover(mode: mode, timerMinutes: minutes)
        }
    }
}

/// 自动纠偏器：发现系统睡眠被外部复位后，有界地重新下发并验证。
///
/// - 重试间隔不小于 3 秒（不会忙等、不会刷写）。
/// - 连续失败达到上限后停止重试，并把真实失败原因交给界面显示。
/// - 条件不再允许常醒（拔电、低电量保护、模式变化）时立即停止重试。
public final class KeepAwakeCorrector {
    public enum Plan: Sendable, Equatable {
        /// 不需要动作。
        case none
        /// 还没到下一次重试的时间。
        case wait(until: Date)
        /// 现在执行一次纠偏。
        case recover
    }

    private let minimumInterval: TimeInterval
    private let maximumAttempts: Int
    private var attempts = 0
    private var lastAttemptAt: Date?
    private var lastError: String?
    private var recovering = false

    public init(minimumInterval: TimeInterval = 3, maximumAttempts: Int = 5) {
        self.minimumInterval = minimumInterval
        self.maximumAttempts = maximumAttempts
    }

    /// 是否正在（或者刚刚）进行自动纠偏。
    public var isRecovering: Bool { recovering }
    /// 最近一次纠偏失败的真实原因。
    public var currentError: String? { lastError }
    /// 本轮纠偏已经尝试的次数。
    public var attemptCount: Int { attempts }

    /// 依据真实状态决定下一步动作。
    public func plan(claimedKeepAwake: Bool,
                     actualSleepDisabled: Bool?,
                     policyAllowsKeepAwake: Bool,
                     now: Date) -> Plan {
        guard claimedKeepAwake else {
            reset()
            return .none
        }
        if actualSleepDisabled == true {
            // 恢复正常：清空重试状态。
            reset()
            return .none
        }
        guard policyAllowsKeepAwake else {
            // 条件不再允许常醒：立即停止重试（释放由策略与助手负责）。
            recovering = false
            attempts = 0
            lastAttemptAt = nil
            return .none
        }
        recovering = true
        guard attempts < maximumAttempts else { return .none }
        if let last = lastAttemptAt, now.timeIntervalSince(last) < minimumInterval {
            return .wait(until: last.addingTimeInterval(minimumInterval))
        }
        return .recover
    }

    /// 纠偏专用的决策：只要还打算保持常醒且策略允许，就按间隔继续重试。
    ///
    /// 不看实际值：接管前 wasDisabled=true 时，实际值可能一直是 true，
    /// 但助手尚未重新接管，不能据此判定"已经恢复"。
    public func planRecovery(intendsKeepAwake: Bool,
                             policyAllowsKeepAwake: Bool,
                             now: Date) -> Plan {
        guard intendsKeepAwake else {
            reset()
            return .none
        }
        guard policyAllowsKeepAwake else {
            // 条件不再允许常醒：立即停止重试。
            recovering = false
            attempts = 0
            lastAttemptAt = nil
            return .none
        }
        recovering = true
        guard attempts < maximumAttempts else { return .none }
        if let last = lastAttemptAt, now.timeIntervalSince(last) < minimumInterval {
            return .wait(until: last.addingTimeInterval(minimumInterval))
        }
        return .recover
    }

    /// 记录一次纠偏结果。
    public func record(success: Bool, error: String? = nil, now: Date) {
        lastAttemptAt = now
        if success {
            attempts = 0
            lastError = nil
            recovering = false
        } else {
            attempts += 1
            lastError = error ?? "重新停用系统睡眠失败"
            recovering = true
        }
    }

    /// 用户主动要求立刻重试：清掉等待时间与失败计数。
    public func requestImmediateRetry() {
        lastAttemptAt = nil
        attempts = 0
        lastError = nil
        recovering = true
    }

    /// 结束本轮纠偏。
    public func reset() {
        attempts = 0
        lastAttemptAt = nil
        lastError = nil
        recovering = false
    }
}

/// 记录"这一次常醒"真正的开始时刻。
///
/// 纠偏会让助手把 startedAt 重置为纠正时刻，这里保留最初的时间，
/// 使"已持续"始终表示同一次常醒。
public final class AwakeSessionTracker {
    public private(set) var startedAt: Date?
    public private(set) var mode: OperatingMode?

    public init() {}

    /// 用助手状态更新会话记录。
    ///
    /// keepAwake=false 不会清空会话：纠偏过程中助手会推送一条瞬态的 keepAwake=false 状态，
    /// 那不是用户关闭了常醒。
    public func update(claimedKeepAwake: Bool,
                       mode: OperatingMode?,
                       helperStartedAt: Date?,
                       now: Date) {
        guard claimedKeepAwake, let mode else { return }
        if startedAt == nil || self.mode != mode {
            startedAt = helperStartedAt ?? now
            self.mode = mode
        }
    }

    /// 处理助手推送的状态。
    ///
    /// - Parameter recoveryActive: 是否正在纠偏。纠偏期间的 keepAwake=false 是瞬态释放，
    ///   不得清空会话起点。
    public func handle(status: HelperStatus?, recoveryActive: Bool, now: Date) {
        guard let status, status.keepAwake else {
            if !recoveryActive { clear() }
            return
        }
        update(claimedKeepAwake: true,
               mode: status.mode,
               helperStartedAt: status.startedAt,
               now: now)
    }

    /// 结束本次常醒会话（用户真正关闭或模式改变时调用）。
    public func clear() {
        startedAt = nil
        mode = nil
    }
}
