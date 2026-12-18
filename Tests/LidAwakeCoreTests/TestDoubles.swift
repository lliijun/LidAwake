import Foundation
import LidAwakeCore

/// 记录调用的假睡眠控制器。
final class FakeSleepController: SleepControlling {
    struct Call: Equatable {
        let enabled: Bool
        let scope: SleepScope
    }

    private(set) var calls: [Call] = []
    private(set) var restoreToDefaultCalls = 0
    var errorToThrow: Error?
    /// 控制"本程序是否有需要恢复的改动"。
    var outcome: SleepControlOutcome = .applied

    @discardableResult
    func setKeepAwake(_ enabled: Bool, scope: SleepScope) throws -> SleepControlOutcome {
        calls.append(Call(enabled: enabled, scope: scope))
        if let errorToThrow { throw errorToThrow }
        return outcome
    }

    func restoreToSystemDefault() throws {
        restoreToDefaultCalls += 1
        if let errorToThrow { throw errorToThrow }
    }
}

final class FakeSnapshotSource {
    var snapshot: PowerSnapshot
    init(_ snapshot: PowerSnapshot) {
        self.snapshot = snapshot
    }
}

final class FakeClock {
    var current: Date

    init(_ current: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.current = current
    }

    func advance(_ seconds: TimeInterval) {
        current = current.addingTimeInterval(seconds)
    }
}

enum TestError: LocalizedError, Equatable {
    case boom(String)

    var errorDescription: String? {
        switch self {
        case .boom(let message): return message
        }
    }
}

func makeSnapshot(source: PowerSource = .ac,
                  batteryPercent: Int? = 80,
                  isCharging: Bool? = true,
                  lidClosed: Bool = false,
                  systemSleepDisabled: Bool = false,
                  externalDisplayCount: Int = 0) -> PowerSnapshot {
    PowerSnapshot(source: source,
                  batteryPercent: batteryPercent,
                  isCharging: isCharging,
                  lidClosed: lidClosed,
                  systemSleepDisabled: systemSleepDisabled,
                  externalDisplayCount: externalDisplayCount)
}
