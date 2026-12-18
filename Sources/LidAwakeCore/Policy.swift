import Foundation

/// 策略参数。
public struct PolicyConfig: Sendable, Equatable {
    /// 低电量保护阈值（百分比，含）。仅在"接电但没有在充电"时起作用。
    public static let defaultLowBatteryThreshold = 20
    public static let lowBatteryThresholdRange = 5...50

    public var lowBatteryThreshold: Int

    public init(lowBatteryThreshold: Int = PolicyConfig.defaultLowBatteryThreshold) {
        self.lowBatteryThreshold = PolicyConfig.clampThreshold(lowBatteryThreshold)
    }

    public static func clampThreshold(_ value: Int) -> Int {
        min(max(value, lowBatteryThresholdRange.lowerBound), lowBatteryThresholdRange.upperBound)
    }
}

/// 一次策略判定结果。
public struct PolicyDecision: Sendable, Equatable {
    public var keepAwake: Bool
    public var reason: AwakeReason

    public init(keepAwake: Bool, reason: AwakeReason) {
        self.keepAwake = keepAwake
        self.reason = reason
    }
}

/// 纯函数策略引擎：决定是否应当保持常醒，以及原因。
///
/// 规则（全部模式通用）：
/// 1. 没有请求 → 不常醒；
/// 2. 供电状态未知 → 释放（最保守）；
/// 3. 电池供电 → 释放（拔电即放开，电量再高也不例外）；
/// 4. 接电但无法确认正在充电、且电量 ≤ 阈值 → 释放（低电量保护）；
/// 5. 其余情况按请求执行：自动 / 手动 / 定时。
public enum PolicyEngine {
    public static func decide(request: AwakeRequest,
                              snapshot: PowerSnapshot,
                              config: PolicyConfig,
                              now: Date) -> PolicyDecision {
        guard request.mode != .off else {
            return PolicyDecision(keepAwake: false, reason: .idle)
        }

        // 供电未知：按最保守处理，先释放。
        if snapshot.source == .unknown {
            return PolicyDecision(keepAwake: false, reason: .powerUnknown)
        }

        // 电池供电：所有模式一律释放。
        if snapshot.source == .battery {
            return PolicyDecision(keepAwake: false, reason: .powerUnplugged)
        }

        // 低电量保护：接电但无法确认正在充电、且电量过低。
        if batteryProtectionTriggered(snapshot: snapshot, config: config) {
            return PolicyDecision(keepAwake: false,
                                  reason: .lowBattery(percent: snapshot.batteryPercent,
                                                     threshold: config.lowBatteryThreshold))
        }

        switch request {
        case .none:
            return PolicyDecision(keepAwake: false, reason: .idle)
        case .auto:
            return PolicyDecision(keepAwake: true, reason: .autoOnAC)
        case .manual:
            return PolicyDecision(keepAwake: true, reason: .manual)
        case .timed(_, let until):
            if now >= until {
                return PolicyDecision(keepAwake: false, reason: .timerExpired)
            }
            return PolicyDecision(keepAwake: true, reason: .timed(remaining: until.timeIntervalSince(now)))
        }
    }

    /// 低电量保护触发条件：接电、且无法确认正在充电、电量 ≤ 阈值。
    public static func batteryProtectionTriggered(snapshot: PowerSnapshot, config: PolicyConfig) -> Bool {
        guard snapshot.source == .ac else { return false }
        guard snapshot.isCharging != true else { return false }
        guard let percent = snapshot.batteryPercent else { return false }
        return percent <= config.lowBatteryThreshold
    }
}
