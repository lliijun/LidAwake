import XCTest
@testable import LidAwakeCore

/// 假的纠偏驱动：记录助手协议调用顺序。
final class FakeRecoveryDriver: KeepAwakeRecoveryDriver {
    private(set) var calls: [String] = []
    var errorToThrow: Error?
    /// 只让"重新接管"失败（模拟释放成功、接管失败）。
    var takeOverError: Error?
    var status: HelperStatus?

    func releaseTakeover() throws -> HelperStatus {
        calls.append("release")
        if let errorToThrow { throw errorToThrow }
        return status ?? makeStatus(keepAwake: false)
    }

    func takeOver(mode: OperatingMode, timerMinutes: Int?) throws -> HelperStatus {
        calls.append("takeOver:\(mode.rawValue):\(timerMinutes.map(String.init) ?? "-")")
        if let takeOverError { throw takeOverError }
        if let errorToThrow { throw errorToThrow }
        return status ?? makeStatus(keepAwake: true)
    }
}

func makeStatus(keepAwake: Bool,
                mode: OperatingMode = .auto,
                startedAt: Date? = nil,
                pendingRestore: Bool = false,
                lastError: String? = nil,
                systemSleepDisabled: Bool? = nil,
                threshold: Int = 20) -> HelperStatus {
    HelperStatus(powerSource: .ac,
                 batteryPercent: 80,
                 isCharging: true,
                 lidClosed: true,
                 externalDisplayCount: 0,
                 systemSleepDisabled: systemSleepDisabled ?? keepAwake,
                 keepAwake: keepAwake,
                 mode: mode,
                 reason: keepAwake ? .autoOnAC : .idle,
                 startedAt: startedAt,
                 threshold: threshold,
                 timerDeadline: nil,
                 timerMinutes: nil,
                 lastError: lastError,
                 pendingRestore: pendingRestore,
                 helperVersion: HelperVersion.current)
}

final class KeepAwakeTruthTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    // MARK: - 真实状态

    func testEffectiveOnlyWhenSystemReallyDisabledSleep() {
        let truth = KeepAwakeTruthBuilder.build(status: makeStatus(keepAwake: true),
                                                 actualSleepDisabled: true)
        XCTAssertEqual(truth.health, .effective)
        XCTAssertTrue(truth.isEffective)
    }

    /// 助手声称常醒但系统实际没有停用睡眠时，必须报"未生效"，不能报正常。
    func testMismatchIsReportedWhenSystemResetsSleep() {
        let truth = KeepAwakeTruthBuilder.build(status: makeStatus(keepAwake: true),
                                                 actualSleepDisabled: false)
        XCTAssertEqual(truth.health, .mismatch)
        XCTAssertFalse(truth.isEffective)
        XCTAssertNotNil(truth.message)
    }

    /// 读不到实际状态视为失败，不能显示成正常常醒。
    func testUnreadableStateIsNotTreatedAsSuccess() {
        let truth = KeepAwakeTruthBuilder.build(status: makeStatus(keepAwake: true),
                                                 actualSleepDisabled: nil)
        XCTAssertEqual(truth.health, .unverifiable)
        XCTAssertFalse(truth.isEffective)
    }

    /// 程序从未接管时，系统被别的工具停用睡眠不得被认领。
    func testOtherToolsSettingIsNotClaimed() {
        let truth = KeepAwakeTruthBuilder.build(status: makeStatus(keepAwake: false),
                                                 actualSleepDisabled: true)
        XCTAssertEqual(truth.health, .inactive)
        XCTAssertFalse(truth.isEffective)
    }

    func testRecoveryFailureIsSurfaced() {
        let truth = KeepAwakeTruthBuilder.build(status: makeStatus(keepAwake: true),
                                                 actualSleepDisabled: false,
                                                 recovering: true,
                                                 recoveryError: "pmset 未生效")
        XCTAssertEqual(truth.health, .mismatchFailed)
        XCTAssertEqual(truth.message, "pmset 未生效")
    }

    /// 释放成功但重新接管失败：助手已是"未常醒"，也必须报"未生效/恢复失败"，
    /// 不能退回"未常醒"把错误丢掉。
    func testReleaseSucceededButTakeOverFailedIsNotReportedAsNormal() {
        let truth = KeepAwakeTruthBuilder.build(status: makeStatus(keepAwake: false, mode: .off),
                                                 actualSleepDisabled: false,
                                                 recovering: true,
                                                 recoveryError: "特权助手拒绝了操作")
        XCTAssertEqual(truth.health, .mismatchFailed)
        XCTAssertEqual(truth.message, "特权助手拒绝了操作")
        XCTAssertFalse(truth.isEffective)
    }

    /// 接管尚未完成时显示"正在恢复"，不得显示成正常的"未常醒"。
    func testTakeOverPendingIsReportedAsRecovering() {
        let truth = KeepAwakeTruthBuilder.build(status: makeStatus(keepAwake: false, mode: .off),
                                                 actualSleepDisabled: false,
                                                 recovering: true)
        XCTAssertEqual(truth.health, .mismatch)
        XCTAssertFalse(truth.isEffective)
        XCTAssertNotNil(truth.message)
    }

    // MARK: - 有界重试

    func testRetryIntervalIsAtLeastThreeSeconds() {
        let corrector = KeepAwakeCorrector()
        XCTAssertEqual(corrector.plan(claimedKeepAwake: true,
                                      actualSleepDisabled: false,
                                      policyAllowsKeepAwake: true,
                                      now: now), .recover)
        corrector.record(success: false, error: "失败", now: now)
        let second = corrector.plan(claimedKeepAwake: true,
                                    actualSleepDisabled: false,
                                    policyAllowsKeepAwake: true,
                                    now: now.addingTimeInterval(1))
        XCTAssertEqual(second, .wait(until: now.addingTimeInterval(3)))
        XCTAssertEqual(corrector.plan(claimedKeepAwake: true,
                                      actualSleepDisabled: false,
                                      policyAllowsKeepAwake: true,
                                      now: now.addingTimeInterval(3)), .recover)
    }

    /// 重试有界：连续失败到上限后不再反复下发。
    func testRetryIsBounded() {
        let corrector = KeepAwakeCorrector(maximumAttempts: 3)
        var time = now
        for _ in 0..<3 {
            XCTAssertEqual(corrector.plan(claimedKeepAwake: true,
                                          actualSleepDisabled: false,
                                          policyAllowsKeepAwake: true,
                                          now: time), .recover)
            corrector.record(success: false, error: "失败", now: time)
            time = time.addingTimeInterval(5)
        }
        XCTAssertEqual(corrector.plan(claimedKeepAwake: true,
                                      actualSleepDisabled: false,
                                      policyAllowsKeepAwake: true,
                                      now: time), .none)
        XCTAssertEqual(corrector.currentError, "失败")
    }

    /// 条件不再允许常醒（拔电）时立即停止重试。
    func testRetryStopsWhenPolicyDisallowsKeepAwake() {
        let corrector = KeepAwakeCorrector()
        _ = corrector.plan(claimedKeepAwake: true,
                           actualSleepDisabled: false,
                           policyAllowsKeepAwake: true,
                           now: now)
        corrector.record(success: false, error: "失败", now: now)
        XCTAssertEqual(corrector.plan(claimedKeepAwake: true,
                                      actualSleepDisabled: false,
                                      policyAllowsKeepAwake: false,
                                      now: now.addingTimeInterval(10)), .none)
        XCTAssertFalse(corrector.isRecovering)
    }

    /// 恢复正常后清空重试状态。
    func testSuccessClearsRetryState() {
        let corrector = KeepAwakeCorrector()
        _ = corrector.plan(claimedKeepAwake: true, actualSleepDisabled: false,
                           policyAllowsKeepAwake: true, now: now)
        corrector.record(success: true, now: now)
        XCTAssertNil(corrector.currentError)
        XCTAssertFalse(corrector.isRecovering)
        XCTAssertEqual(corrector.plan(claimedKeepAwake: true, actualSleepDisabled: true,
                                      policyAllowsKeepAwake: true, now: now), .none)
    }

    // MARK: - 纠偏动作

    /// 纠偏必须真正让助手重新下发：先释放、再接管。
    func testRecoveryReleasesThenTakesOver() {
        let driver = FakeRecoveryDriver()
        let result = KeepAwakeRecovery.perform(driver: driver, mode: .auto, timerMinutes: nil)
        XCTAssertEqual(driver.calls, ["release", "takeOver:auto:-"])
        XCTAssertTrue(result.succeeded)
        XCTAssertTrue(result.takeOverStatus?.keepAwake ?? false)
    }

    /// 释放成功但接管失败：结果必须带回释放阶段的状态与失败原因，
    /// 这样界面才能显示真实失败而不是"未常醒"。
    func testRecoveryReportsReleaseStatusAndErrorWhenTakeOverFails() {
        let driver = FakeRecoveryDriver()
        driver.takeOverError = KeepAwakeRecoveryError.noResponse
        let result = KeepAwakeRecovery.perform(driver: driver, mode: .auto, timerMinutes: nil)
        XCTAssertEqual(driver.calls, ["release", "takeOver:auto:-"])
        XCTAssertFalse(result.succeeded)
        XCTAssertNotNil(result.error)
        XCTAssertEqual(result.releaseStatus?.keepAwake, false, "必须带回释放阶段的状态")
        XCTAssertNil(result.takeOverStatus)
    }

    // MARK: - 纠偏决策

    /// 释放成功但接管未成功：只要目标还在，就要继续有界重试。
    func testPlannerKeepsRetryingWhileTargetIsActive() {
        let corrector = KeepAwakeCorrector(minimumInterval: 5, maximumAttempts: 5)
        let target = KeepAwakeRecoveryPlanner.Target(mode: .auto)
        let action = KeepAwakeRecoveryPlanner.action(status: makeStatus(keepAwake: false, mode: .off),
                                                      target: target,
                                                      actualSleepDisabled: false,
                                                      policyAllows: true,
                                                      now: now,
                                                      corrector: corrector)
        XCTAssertEqual(action, .recover(mode: .auto, timerMinutes: nil))
    }

    /// 重试间隔至少 5 秒。
    func testPlannerWaitsAtLeastFiveSecondsBetweenAttempts() {
        let corrector = KeepAwakeCorrector(minimumInterval: 5, maximumAttempts: 5)
        let target = KeepAwakeRecoveryPlanner.Target(mode: .auto)
        _ = KeepAwakeRecoveryPlanner.action(status: makeStatus(keepAwake: true),
                                             target: target,
                                             actualSleepDisabled: false,
                                             policyAllows: true,
                                             now: now,
                                             corrector: corrector)
        corrector.record(success: false, error: "失败", now: now)
        let action = KeepAwakeRecoveryPlanner.action(status: makeStatus(keepAwake: false, mode: .off),
                                                      target: target,
                                                      actualSleepDisabled: false,
                                                      policyAllows: true,
                                                      now: now.addingTimeInterval(2),
                                                      corrector: corrector)
        XCTAssertEqual(action, .wait(until: now.addingTimeInterval(5)))
    }

    /// 耗尽重试次数后不再自动下发，但仍保留目标与可见错误，等待用户手动重试。
    func testPlannerStopsAfterBoundedAttemptsButKeepsTarget() {
        let corrector = KeepAwakeCorrector(minimumInterval: 5, maximumAttempts: 2)
        let target = KeepAwakeRecoveryPlanner.Target(mode: .auto)
        var time = now
        for _ in 0..<2 {
            let action = KeepAwakeRecoveryPlanner.action(status: makeStatus(keepAwake: false, mode: .off),
                                                          target: target,
                                                          actualSleepDisabled: false,
                                                          policyAllows: true,
                                                          now: time,
                                                          corrector: corrector)
            XCTAssertEqual(action, .recover(mode: .auto, timerMinutes: nil))
            corrector.record(success: false, error: "接管失败", now: time)
            time = time.addingTimeInterval(6)
        }
        let action = KeepAwakeRecoveryPlanner.action(status: makeStatus(keepAwake: false, mode: .off),
                                                      target: target,
                                                      actualSleepDisabled: false,
                                                      policyAllows: true,
                                                      now: time,
                                                      corrector: corrector)
        XCTAssertEqual(action, .none)
        XCTAssertEqual(corrector.currentError, "接管失败")
        // 用户手动重试：清掉等待时间与失败计数后立刻可以再试。
        corrector.requestImmediateRetry()
        XCTAssertEqual(KeepAwakeRecoveryPlanner.action(status: makeStatus(keepAwake: false, mode: .off),
                                                        target: target,
                                                        actualSleepDisabled: false,
                                                        policyAllows: true,
                                                        now: time,
                                                        corrector: corrector),
                       .recover(mode: .auto, timerMinutes: nil))
    }

    /// 条件不再允许常醒（拔电、低电量）时取消目标。
    func testPlannerCancelsTargetWhenPolicyDisallows() {
        let corrector = KeepAwakeCorrector()
        let target = KeepAwakeRecoveryPlanner.Target(mode: .auto)
        let action = KeepAwakeRecoveryPlanner.action(status: makeStatus(keepAwake: false, mode: .off),
                                                      target: target,
                                                      actualSleepDisabled: false,
                                                      policyAllows: false,
                                                      now: now,
                                                      corrector: corrector)
        XCTAssertEqual(action, .cancel)
    }

    /// 接管成功（助手接管且系统确实停用）后目标结束。
    func testPlannerReportsRecovered() {
        let corrector = KeepAwakeCorrector()
        let target = KeepAwakeRecoveryPlanner.Target(mode: .auto)
        let action = KeepAwakeRecoveryPlanner.action(status: makeStatus(keepAwake: true),
                                                      target: target,
                                                      actualSleepDisabled: true,
                                                      policyAllows: true,
                                                      now: now,
                                                      corrector: corrector)
        XCTAssertEqual(action, .recovered)
    }

    /// 没有目标、助手也没在常醒时不误触发。
    func testPlannerDoesNothingWithoutTargetOrClaim() {
        let corrector = KeepAwakeCorrector()
        let action = KeepAwakeRecoveryPlanner.action(status: makeStatus(keepAwake: false, mode: .off),
                                                      target: nil,
                                                      actualSleepDisabled: false,
                                                      policyAllows: true,
                                                      now: now,
                                                      corrector: corrector)
        XCTAssertEqual(action, .none)
    }

    /// 定时模式的纠偏不得把截止时刻延后。
    func testPlannerNeverPostponesTheTimerDeadline() {
        let deadline = now.addingTimeInterval(30 * 60)
        let target = KeepAwakeRecoveryPlanner.Target(mode: .timed, deadline: deadline)
        XCTAssertEqual(target.remainingMinutes(now: now), 30)
        XCTAssertEqual(target.remainingMinutes(now: now.addingTimeInterval(90)), 28)
        XCTAssertEqual(target.remainingMinutes(now: deadline.addingTimeInterval(10)), 0)
    }

    // MARK: - 持续时长

    /// 纠偏后 startedAt 不能被清零。
    func testSessionStartedAtSurvivesCorrection() {
        let tracker = AwakeSessionTracker()
        let started = now.addingTimeInterval(-3600)
        tracker.update(claimedKeepAwake: true, mode: .auto, helperStartedAt: started, now: now)
        XCTAssertEqual(tracker.startedAt, started)
        // 纠偏之后助手把 startedAt 重置成纠正时刻，会话起点必须保持不变。
        tracker.update(claimedKeepAwake: true, mode: .auto, helperStartedAt: now, now: now)
        XCTAssertEqual(tracker.startedAt, started)
    }

    /// 真实顺序：T0 生效 → 中间广播 keepAwake=false（纠偏造成的瞬态释放）→
    /// 最终广播 keepAwake=true 且助手 startedAt=T1 → 会话起点仍是 T0。
    func testTransientReleaseBroadcastDoesNotResetSession() {
        let tracker = AwakeSessionTracker()
        let t0 = now.addingTimeInterval(-3600)
        tracker.handle(status: makeStatus(keepAwake: true, mode: .auto, startedAt: t0),
                       recoveryActive: false,
                       now: now)
        XCTAssertEqual(tracker.startedAt, t0)
        // 纠偏中的瞬态释放：助手先把状态推成 keepAwake=false。
        tracker.handle(status: makeStatus(keepAwake: false, mode: .off),
                       recoveryActive: true,
                       now: now)
        XCTAssertEqual(tracker.startedAt, t0, "纠偏造成的瞬态释放不得清空会话起点")
        // 重新接管成功：助手的 startedAt 变成 T1，会话起点必须仍是 T0。
        tracker.handle(status: makeStatus(keepAwake: true, mode: .auto, startedAt: now),
                       recoveryActive: true,
                       now: now)
        XCTAssertEqual(tracker.startedAt, t0)
    }

    /// 只有用户真正关闭时才结束会话。
    func testSessionEndsOnlyOnRealRelease() {
        let tracker = AwakeSessionTracker()
        tracker.handle(status: makeStatus(keepAwake: true, mode: .auto, startedAt: now),
                       recoveryActive: false,
                       now: now)
        tracker.handle(status: makeStatus(keepAwake: false, mode: .off),
                       recoveryActive: false,
                       now: now)
        XCTAssertNil(tracker.startedAt)
    }

    // MARK: - 定时模式纠偏

    /// 首次纠偏（还没有 target）也必须从当前 status 的截止时刻算剩余分钟，
    /// 不能因为 target 为空就退化成 1 分钟。
    func testFirstRecoveryOfTimedModeUsesRemainingMinutes() {
        let corrector = KeepAwakeCorrector(minimumInterval: 5, maximumAttempts: 5)
        var status = makeStatus(keepAwake: true, mode: .timed)
        status.timerDeadline = now.addingTimeInterval(25 * 60)
        let action = KeepAwakeRecoveryPlanner.action(status: status,
                                                      target: nil,
                                                      actualSleepDisabled: false,
                                                      policyAllows: true,
                                                      now: now,
                                                      corrector: corrector)
        XCTAssertEqual(action, .recover(mode: .timed, timerMinutes: 25))
    }

    /// 实际传给助手的定时分钟数必须是剩余分钟，而不是 1。
    func testTimedRecoveryPassesRemainingMinutesToHelper() {
        let driver = FakeRecoveryDriver()
        _ = KeepAwakeRecovery.perform(driver: driver, mode: .timed, timerMinutes: 25)
        XCTAssertEqual(driver.calls, ["release", "takeOver:timed:25"])
    }

    /// 原始截止时刻之后到期能正常释放（不再重新接管）。
    func testTimedRecoveryStopsAfterOriginalDeadline() {
        let corrector = KeepAwakeCorrector(minimumInterval: 5, maximumAttempts: 5)
        let deadline = now.addingTimeInterval(25 * 60)
        let target = KeepAwakeRecoveryPlanner.Target(mode: .timed, deadline: deadline)
        let action = KeepAwakeRecoveryPlanner.action(status: makeStatus(keepAwake: false, mode: .off),
                                                      target: target,
                                                      actualSleepDisabled: false,
                                                      policyAllows: true,
                                                      now: deadline.addingTimeInterval(10),
                                                      corrector: corrector)
        XCTAssertEqual(action, .cancel)
    }

    /// 剩余不足 1 分钟：不能重新开一个更长的定时。
    func testTimedRecoveryDoesNotExtendWhenUnderOneMinuteRemains() {
        let corrector = KeepAwakeCorrector(minimumInterval: 5, maximumAttempts: 5)
        let deadline = now.addingTimeInterval(30)
        let target = KeepAwakeRecoveryPlanner.Target(mode: .timed, deadline: deadline)
        XCTAssertEqual(target.remainingMinutes(now: now), 0, "不足 1 分钟不得延长")
        var status = makeStatus(keepAwake: true, mode: .timed)
        status.timerDeadline = deadline
        let action = KeepAwakeRecoveryPlanner.action(status: status,
                                                      target: nil,
                                                      actualSleepDisabled: false,
                                                      policyAllows: true,
                                                      now: now,
                                                      corrector: corrector)
        XCTAssertEqual(action, .cancel)
    }

    // MARK: - 接管失败但实际值为 true（接管前 wasDisabled=true）

    /// 接管前 wasDisabled=true 时，释放后实际值仍是 true；
    /// 只要助手还没重新接管，就必须继续重试，不能当成已经恢复。
    func testTargetPathKeepsRetryingWhenActualIsTrueButHelperNotTakenOver() {
        let corrector = KeepAwakeCorrector(minimumInterval: 5, maximumAttempts: 5)
        let target = KeepAwakeRecoveryPlanner.Target(mode: .auto)
        corrector.record(success: false, error: "接管失败", now: now)
        let action = KeepAwakeRecoveryPlanner.action(status: makeStatus(keepAwake: false, mode: .off),
                                                      target: target,
                                                      actualSleepDisabled: true,
                                                      policyAllows: true,
                                                      now: now.addingTimeInterval(6),
                                                      corrector: corrector)
        XCTAssertEqual(action, .recover(mode: .auto, timerMinutes: nil))
        XCTAssertEqual(corrector.currentError, "接管失败", "重试状态不能被实际值 true 重置")
        XCTAssertTrue(corrector.isRecovering)
    }

    /// 该状态下界面必须显示"恢复失败/正在恢复"，不能显示"未常醒"。
    func testTruthShowsRecoveryFailureWhenHelperReleasedButActualIsTrue() {
        let truth = KeepAwakeTruthBuilder.build(status: makeStatus(keepAwake: false, mode: .off),
                                                 actualSleepDisabled: true,
                                                 recovering: true,
                                                 recoveryError: "接管失败")
        XCTAssertEqual(truth.health, .mismatchFailed)
        XCTAssertFalse(truth.isEffective)
    }

    /// 助手重新接管且系统确实停用睡眠后才算恢复成功。
    func testTargetPathReportsRecoveredOnlyWhenHelperClaimed() {
        let corrector = KeepAwakeCorrector(minimumInterval: 5, maximumAttempts: 5)
        let target = KeepAwakeRecoveryPlanner.Target(mode: .auto)
        let action = KeepAwakeRecoveryPlanner.action(status: makeStatus(keepAwake: true),
                                                      target: target,
                                                      actualSleepDisabled: true,
                                                      policyAllows: true,
                                                      now: now,
                                                      corrector: corrector)
        XCTAssertEqual(action, .recovered)
    }

    // MARK: - 纠偏验证

    /// 本地读不到实际状态：一律算失败，不能因为别的读数说"已停用"就当成功。
    func testVerificationFailsWhenLocalReadIsNil() {
        let verification = KeepAwakeRecoveryVerifier.verify(localSleepDisabled: nil)
        XCTAssertEqual(verification, .failed("无法确认系统睡眠状态（读取失败），已保留接管并会重试"))
    }

    /// 只有本地确实读到 true 才算恢复成功。
    func testVerificationSucceedsOnlyWhenLocalReadIsTrue() {
        XCTAssertEqual(KeepAwakeRecoveryVerifier.verify(localSleepDisabled: true), .succeeded)
        XCTAssertNotEqual(KeepAwakeRecoveryVerifier.verify(localSleepDisabled: false), .succeeded)
    }

    /// 本地读 nil 记为失败后：有可见错误、目标仍在、有界重试继续。
    func testNilLocalReadKeepsBoundedRetryAndShowsError() {
        let corrector = KeepAwakeCorrector(minimumInterval: 5, maximumAttempts: 5)
        let target = KeepAwakeRecoveryPlanner.Target(mode: .auto)
        let verification = KeepAwakeRecoveryVerifier.verify(localSleepDisabled: nil)
        guard case .failed(let message) = verification else {
            return XCTFail("本地读不到必须判为失败")
        }
        corrector.record(success: false, error: message, now: now)
        XCTAssertTrue(corrector.isRecovering)
        XCTAssertEqual(corrector.currentError, message)
        // 间隔未到就等待（不会忙等），间隔到了继续重试。
        XCTAssertEqual(KeepAwakeRecoveryPlanner.action(status: makeStatus(keepAwake: false, mode: .off),
                                                        target: target,
                                                        actualSleepDisabled: nil,
                                                        policyAllows: true,
                                                        now: now.addingTimeInterval(1),
                                                        corrector: corrector),
                       .wait(until: now.addingTimeInterval(5)))
        XCTAssertEqual(KeepAwakeRecoveryPlanner.action(status: makeStatus(keepAwake: false, mode: .off),
                                                        target: target,
                                                        actualSleepDisabled: nil,
                                                        policyAllows: true,
                                                        now: now.addingTimeInterval(5),
                                                        corrector: corrector),
                       .recover(mode: .auto, timerMinutes: nil))
    }

    /// 本地读不到 + 已有错误：界面必须显示"恢复失败"，不能静默成 unverifiable。
    func testTruthShowsVisibleFailureWhenLocalReadIsNil() {
        let truth = KeepAwakeTruthBuilder.build(status: makeStatus(keepAwake: true),
                                                 actualSleepDisabled: nil,
                                                 recovering: true,
                                                 recoveryError: "无法确认系统睡眠状态（读取失败），已保留接管并会重试")
        XCTAssertEqual(truth.health, .mismatchFailed)
        XCTAssertFalse(truth.isEffective)
        XCTAssertEqual(truth.message, "无法确认系统睡眠状态（读取失败），已保留接管并会重试")
    }

    // MARK: - 文案

    private func context(truth: KeepAwakeTruth, status: HelperStatus) -> MenuContext {
        MenuContext(helper: .ready,
                    status: status,
                    snapshot: makeSnapshot(source: .ac, systemSleepDisabled: false),
                    loginItem: .enabled,
                    legacyPending: false,
                    rememberedThreshold: 20,
                    now: now,
                    truth: truth)
    }

    /// 实际值被复位时，菜单不能显示"常醒中"。
    func testMenuDoesNotClaimKeepAwakeWhenSleepWasReset() {
        let status = makeStatus(keepAwake: true, mode: .auto, startedAt: now.addingTimeInterval(-3600))
        let truth = KeepAwakeTruthBuilder.build(status: status, actualSleepDisabled: false)
        let titles = MenuModelBuilder.build(context(truth: truth, status: status)).map { $0.title }
        XCTAssertFalse(titles.contains { $0.hasPrefix("状态：常醒中") })
        XCTAssertTrue(titles.contains { $0.contains("常醒未生效") })
    }

    func testMenuShowsKeepAwakeWhenActuallyEffective() {
        let status = makeStatus(keepAwake: true, mode: .auto, startedAt: now.addingTimeInterval(-3600))
        let truth = KeepAwakeTruthBuilder.build(status: status, actualSleepDisabled: true)
        let titles = MenuModelBuilder.build(context(truth: truth, status: status)).map { $0.title }
        XCTAssertTrue(titles.contains { $0.hasPrefix("状态：常醒中") })
    }

    /// 恢复失败：菜单必须显示真实错误并给出"立刻重试"。
    func testMenuShowsRecoveryFailureWithRetryAction() {
        let status = makeStatus(keepAwake: false, mode: .off)
        let truth = KeepAwakeTruthBuilder.build(status: status,
                                                actualSleepDisabled: false,
                                                recovering: true,
                                                recoveryError: "特权助手拒绝了操作")
        let items = MenuModelBuilder.build(context(truth: truth, status: status))
        XCTAssertTrue(items.contains { $0.title.contains("状态：常醒未生效") })
        XCTAssertTrue(items.contains { $0.action == .retryKeepAwake && $0.title.contains("特权助手拒绝了操作") })
    }

    /// --check 文本报告必须与真实状态一致。
    func testCheckReportReflectsRealState() {
        let status = makeStatus(keepAwake: true, mode: .auto, startedAt: now.addingTimeInterval(-60))
        let truth = KeepAwakeTruthBuilder.build(status: status, actualSleepDisabled: false)
        let lines = CheckReportBuilder.build(status: status,
                                             snapshot: makeSnapshot(source: .ac, systemSleepDisabled: false),
                                             helper: .ready,
                                             loginItem: .enabled,
                                             threshold: 20,
                                             now: now,
                                             truth: truth)
        let text = lines.joined(separator: "\n")
        XCTAssertTrue(text.contains("常醒未生效"))
        XCTAssertFalse(text.contains("本程序：常醒中"))
        XCTAssertTrue(text.contains("系统睡眠：可用"))
    }

    /// 接管失败时 --check 也不能报"未常醒"而丢掉错误。
    func testCheckReportShowsRecoveryFailure() {
        let status = makeStatus(keepAwake: false, mode: .off)
        let truth = KeepAwakeTruthBuilder.build(status: status,
                                                actualSleepDisabled: false,
                                                recovering: true,
                                                recoveryError: "接管失败")
        let lines = CheckReportBuilder.build(status: status,
                                             snapshot: makeSnapshot(source: .ac, systemSleepDisabled: false),
                                             helper: .ready,
                                             loginItem: .enabled,
                                             threshold: 20,
                                             now: now,
                                             truth: truth)
        let text = lines.joined(separator: "\n")
        XCTAssertTrue(text.contains("常醒未生效"))
        XCTAssertTrue(text.contains("接管失败"))
        XCTAssertFalse(text.contains("本程序：未常醒"))
    }

    func testCheckReportShowsUnreadableSleepState() {
        let status = makeStatus(keepAwake: true, mode: .auto)
        let truth = KeepAwakeTruthBuilder.build(status: status, actualSleepDisabled: nil)
        let lines = CheckReportBuilder.build(status: status,
                                             snapshot: makeSnapshot(source: .ac, systemSleepDisabled: false),
                                             helper: .ready,
                                             loginItem: .enabled,
                                             threshold: 20,
                                             now: now,
                                             truth: truth)
        let text = lines.joined(separator: "\n")
        XCTAssertTrue(text.contains("未知（读取失败）"))
        XCTAssertTrue(text.contains("无法确认常醒是否生效"))
    }
}
