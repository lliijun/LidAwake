import Foundation

/// 一次睡眠设置操作的结果。
public enum SleepControlOutcome: Equatable, Sendable {
    /// 系统设置已被本程序改动，或已按记录恢复。
    case applied
    /// 本程序没有留下需要恢复的改动，系统完全未被触碰。
    case nothingToRestore
}

/// 执行"禁用/恢复系统睡眠"的能力边界。生产实现只调用固定参数的 pmset。
public protocol SleepControlling: AnyObject {
    /// 启用或关闭常醒。关闭时只有在本程序确实留有改动时才会改动系统。
    @discardableResult
    func setKeepAwake(_ enabled: Bool, scope: SleepScope) throws -> SleepControlOutcome

    /// 强制把系统睡眠恢复为系统默认值（disablesleep 0）。
    /// 只用于清理历史版本留下的改动。
    func restoreToSystemDefault() throws
}

extension SleepControlling {
    public func restoreToSystemDefault() throws {
        _ = try setKeepAwake(false, scope: .anySource)
    }
}

public struct CoordinatorState: Sendable, Equatable {
    public var request: AwakeRequest = .none
    public var config: PolicyConfig = PolicyConfig()
    /// 当前是否真的处于"系统睡眠已停用"状态。
    public var effectiveKeepAwake: Bool = false
    public var reason: AwakeReason = .idle
    /// 本次常醒开始的时刻，用于展示持续时间。
    public var startedAt: Date?
    public var lastError: String?
    /// 上一次恢复失败，需要重试。
    public var pendingRestore: Bool = false
    public var timerDeadline: Date?
    /// 用户选择的定时时长（分钟）。
    public var timerMinutes: Int?
    /// 已经下发给系统的作用范围，用于检测模式切换后需要重新下发。
    public var appliedScope: SleepScope?
    /// 结束的模式所留下的原因（例如"已拔掉电源"），用于菜单如实展示。
    public var stickyReason: AwakeReason?

    public init() {}

    /// 展示用原因：恢复失败时优先提示错误。
    public var effectiveReason: AwakeReason {
        if pendingRestore, let message = lastError {
            return .restoreFailed(message)
        }
        return reason
    }

    /// 本次请求对应的作用范围。
    public var scope: SleepScope {
        switch request {
        case .auto: return .acOnly
        default: return .anySource
        }
    }
}

/// 常醒状态机。所有系统副作用都通过注入的 SleepControlling 发出，便于无副作用测试。
public final class AwakeCoordinator {
    public typealias Clock = () -> Date

    private let controller: SleepControlling
    private let clock: Clock
    private let snapshotProvider: () -> PowerSnapshot
    private let minimumRetryInterval: TimeInterval
    private var lastApplyAttempt: Date?

    public private(set) var state = CoordinatorState()
    public var onStateChange: ((CoordinatorState) -> Void)?

    public init(controller: SleepControlling,
                snapshotProvider: @escaping () -> PowerSnapshot,
                clock: @escaping Clock = { Date() },
                minimumRetryInterval: TimeInterval = 3) {
        self.controller = controller
        self.snapshotProvider = snapshotProvider
        self.clock = clock
        self.minimumRetryInterval = minimumRetryInterval
    }

    public var now: Date { clock() }
    public var currentSnapshot: PowerSnapshot { snapshotProvider() }

    @discardableResult
    public func setRequest(_ request: AwakeRequest) -> CoordinatorState {
        state.request = request
        state.timerDeadline = request.timerDeadline
        state.timerMinutes = request.timerMinutes
        state.stickyReason = nil
        return evaluate()
    }

    @discardableResult
    public func setLowBatteryThreshold(_ value: Int) -> CoordinatorState {
        state.config = PolicyConfig(lowBatteryThreshold: value)
        return evaluate()
    }

    /// 重新评估（供电变化、计时到期等）。
    @discardableResult
    public func tick() -> CoordinatorState {
        evaluate()
    }

    /// 立即恢复系统睡眠并清空请求（用户关闭 / 退出 / 崩溃恢复）。
    @discardableResult
    public func forceRestore() -> CoordinatorState {
        state.request = .none
        state.timerDeadline = nil
        state.timerMinutes = nil
        state.stickyReason = nil
        return evaluate(forceApply: true)
    }

    /// 强制恢复为系统默认睡眠设置，并清空请求。
    @discardableResult
    public func forceRestoreToDefault() -> CoordinatorState {
        state.request = .none
        state.timerDeadline = nil
        state.timerMinutes = nil
        state.stickyReason = nil
        do {
            try controller.restoreToSystemDefault()
            state.effectiveKeepAwake = false
            state.appliedScope = nil
            state.startedAt = nil
            state.pendingRestore = false
            state.lastError = nil
            state.reason = .idle
        } catch {
            state.lastError = "恢复系统默认睡眠设置失败：\(error.localizedDescription)"
            state.pendingRestore = true
            state.effectiveKeepAwake = true
        }
        onStateChange?(state)
        return state
    }

    /// 客户端断开（应用崩溃或被强杀）后的恢复。
    @discardableResult
    public func handleClientGone() -> CoordinatorState {
        forceRestore()
    }

    private func evaluate(forceApply: Bool = false) -> CoordinatorState {
        let now = clock()

        var timerExpired = false
        if case .timed(_, let until) = state.request, now >= until {
            state.request = .none
            state.timerDeadline = nil
            state.timerMinutes = nil
            timerExpired = true
        }

        let snapshot = snapshotProvider()
        var decision = PolicyEngine.decide(request: state.request,
                                            snapshot: snapshot,
                                            config: state.config,
                                            now: now)
        if timerExpired {
            decision.reason = .timerExpired
            state.stickyReason = .timerExpired
        }

        // 拔电或供电未知：手动与定时模式直接结束（不会在重新接电后自动恢复）；
        // 只有自动模式保留意愿，重新接电后由策略自动恢复。
        if !decision.keepAwake, decision.reason.isPowerLoss {
            switch state.request {
            case .manual, .timed:
                state.request = .none
                state.timerDeadline = nil
                state.timerMinutes = nil
                state.stickyReason = decision.reason
            default:
                break
            }
        }

        // 没有请求时，展示上一次结束的原因。
        if !decision.keepAwake, state.request == .none, let sticky = state.stickyReason {
            decision.reason = sticky
        }

        // 作用范围发生变化（例如自动模式 → 手动模式）时也要重新下发。
        let scopeChanged = decision.keepAwake && state.appliedScope != state.scope
        let needsApply = decision.keepAwake != state.effectiveKeepAwake || scopeChanged
        if needsApply || forceApply {
            let last = lastApplyAttempt
            let interval = last.map { now.timeIntervalSince($0) } ?? .greatestFiniteMagnitude
            if forceApply || interval >= minimumRetryInterval {
                lastApplyAttempt = now
                do {
                    _ = try controller.setKeepAwake(decision.keepAwake, scope: state.scope)
                    state.effectiveKeepAwake = decision.keepAwake
                    state.appliedScope = decision.keepAwake ? state.scope : nil
                    state.startedAt = decision.keepAwake ? now : nil
                    state.pendingRestore = false
                    state.lastError = nil
                } catch {
                    let verb = decision.keepAwake ? "启用" : "恢复"
                    state.lastError = "\(verb)系统睡眠设置失败：\(error.localizedDescription)"
                    state.pendingRestore = !decision.keepAwake
                    if !decision.keepAwake {
                        // 恢复失败：系统睡眠仍处于停用状态，保持该认知以便继续重试。
                        state.effectiveKeepAwake = true
                    }
                }
            }
        }

        state.reason = decision.reason
        onStateChange?(state)
        return state
    }
}
