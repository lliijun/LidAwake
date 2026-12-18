import XCTest
@testable import LidAwakeCore

final class CoordinatorTests: XCTestCase {
    private var controller = FakeSleepController()
    private var source = FakeSnapshotSource(makeSnapshot(source: .ac))
    private var clock = FakeClock()
    private var coordinator: AwakeCoordinator!

    override func setUp() {
        super.setUp()
        controller = FakeSleepController()
        source = FakeSnapshotSource(makeSnapshot(source: .ac))
        clock = FakeClock()
        coordinator = AwakeCoordinator(controller: controller,
                                       snapshotProvider: { [weak source] in source?.snapshot ?? .unknown },
                                       clock: { [weak clock] in clock?.current ?? Date() },
                                       minimumRetryInterval: 0)
    }

    func testAutoModeEnablesWithACOnlyScope() {
        coordinator.setRequest(.auto)
        XCTAssertEqual(controller.calls, [FakeSleepController.Call(enabled: true, scope: .acOnly)])
        XCTAssertTrue(coordinator.state.effectiveKeepAwake)
        XCTAssertEqual(coordinator.state.reason, .autoOnAC)
        XCTAssertNotNil(coordinator.state.startedAt)
    }

    func testManualModeUsesAnySourceScope() {
        coordinator.setRequest(.manual)
        XCTAssertEqual(controller.calls, [FakeSleepController.Call(enabled: true, scope: .anySource)])
    }

    func testUnplugReleasesPromptly() {
        coordinator.setRequest(.auto)
        source.snapshot = makeSnapshot(source: .battery, batteryPercent: 90, isCharging: false)
        coordinator.tick()
        XCTAssertEqual(controller.calls.last, FakeSleepController.Call(enabled: false, scope: .acOnly))
        XCTAssertFalse(coordinator.state.effectiveKeepAwake)
        XCTAssertEqual(coordinator.state.reason, .powerUnplugged)
    }

    /// 拔电后只有自动模式保留意愿，重新接电会自动恢复。
    func testAutoModeKeepsIntentAcrossUnplugAndReplug() {
        coordinator.setRequest(.auto)
        source.snapshot = makeSnapshot(source: .battery, batteryPercent: 90, isCharging: false)
        coordinator.tick()
        XCTAssertEqual(coordinator.state.request, .auto, "自动模式在拔电后保留意愿")
        XCTAssertFalse(coordinator.state.effectiveKeepAwake)

        source.snapshot = makeSnapshot(source: .ac)
        coordinator.tick()
        XCTAssertTrue(coordinator.state.effectiveKeepAwake, "重新接电后自动恢复常醒")
        XCTAssertEqual(controller.calls.last?.enabled, true)
    }

    /// 拔电时手动与定时模式直接结束，重新接电不会自动恢复。
    func testManualAndTimedModesEndOnUnplug() {
        coordinator.setRequest(.manual)
        source.snapshot = makeSnapshot(source: .battery, batteryPercent: 99, isCharging: false)
        coordinator.tick()
        XCTAssertEqual(coordinator.state.request, .none, "手动模式在拔电后结束")
        XCTAssertFalse(coordinator.state.effectiveKeepAwake)

        source.snapshot = makeSnapshot(source: .ac)
        coordinator.tick()
        XCTAssertFalse(coordinator.state.effectiveKeepAwake, "重新接电后不应自动恢复手动模式")
    }

    func testTimedModeEndsOnUnplug() {
        coordinator.setRequest(.timed(minutes: 30, until: clock.current.addingTimeInterval(1800)))
        source.snapshot = makeSnapshot(source: .battery, batteryPercent: 99, isCharging: false)
        coordinator.tick()
        XCTAssertEqual(coordinator.state.request, .none)
        XCTAssertNil(coordinator.state.timerDeadline)
    }

    func testUnknownPowerReleasesEvenInManualMode() {
        coordinator.setRequest(.manual)
        source.snapshot = makeSnapshot(source: .unknown, batteryPercent: nil, isCharging: nil)
        coordinator.tick()
        XCTAssertFalse(coordinator.state.effectiveKeepAwake)
        XCTAssertEqual(coordinator.state.reason, .powerUnknown)
    }

    func testTimerExpiresAndClearsRequest() {
        let until = clock.current.addingTimeInterval(60)
        coordinator.setRequest(.timed(minutes: 1, until: until))
        XCTAssertTrue(coordinator.state.effectiveKeepAwake)
        clock.advance(60)
        coordinator.tick()
        XCTAssertFalse(coordinator.state.effectiveKeepAwake)
        XCTAssertEqual(coordinator.state.reason, .timerExpired)
        XCTAssertEqual(coordinator.state.request, .none)
        XCTAssertNil(coordinator.state.timerDeadline)
    }

    func testEnableFailureIsReportedAndRetried() {
        controller.errorToThrow = TestError.boom("pmset 失败")
        coordinator.setRequest(.auto)
        XCTAssertFalse(coordinator.state.effectiveKeepAwake)
        XCTAssertNotNil(coordinator.state.lastError)
        XCTAssertTrue(coordinator.state.lastError?.contains("pmset 失败") ?? false)

        controller.errorToThrow = nil
        coordinator.tick()
        XCTAssertTrue(coordinator.state.effectiveKeepAwake)
        XCTAssertNil(coordinator.state.lastError)
    }

    func testRestoreFailureKeepsPendingRestoreAndAllowsRetry() {
        coordinator.setRequest(.auto)
        controller.errorToThrow = TestError.boom("拒绝访问")
        coordinator.forceRestore()
        XCTAssertTrue(coordinator.state.pendingRestore)
        XCTAssertTrue(coordinator.state.effectiveKeepAwake, "恢复失败时应认为睡眠仍处于停用状态")
        guard case .restoreFailed(let message) = coordinator.state.effectiveReason else {
            return XCTFail("应当报告恢复失败")
        }
        XCTAssertTrue(message.contains("拒绝访问"))

        controller.errorToThrow = nil
        coordinator.forceRestore()
        XCTAssertFalse(coordinator.state.pendingRestore)
        XCTAssertFalse(coordinator.state.effectiveKeepAwake)
        XCTAssertNil(coordinator.state.lastError)
    }

    /// 本程序没有留下改动时，恢复不应该被算作失败，也不该反复重试。
    func testRestoreWithoutOwnChangeIsNotAnError() {
        controller.outcome = .nothingToRestore
        coordinator.forceRestore()
        XCTAssertFalse(coordinator.state.pendingRestore)
        XCTAssertNil(coordinator.state.lastError)
        XCTAssertFalse(coordinator.state.effectiveKeepAwake)
    }

    func testClientGoneRestoresSleep() {
        coordinator.setRequest(.auto)
        coordinator.handleClientGone()
        XCTAssertFalse(coordinator.state.effectiveKeepAwake)
        XCTAssertEqual(coordinator.state.request, .none)
        XCTAssertEqual(controller.calls.last?.enabled, false)
    }

    /// 拔电后开启方退出：不能留下"重新接电就自动恢复"的遗留。
    func testClientGoneAfterUnplugLeavesNoIntent() {
        coordinator.setRequest(.auto)
        source.snapshot = makeSnapshot(source: .battery, batteryPercent: 90, isCharging: false)
        coordinator.tick()
        coordinator.handleClientGone()
        XCTAssertEqual(coordinator.state.request, .none)

        source.snapshot = makeSnapshot(source: .ac)
        coordinator.tick()
        XCTAssertFalse(coordinator.state.effectiveKeepAwake, "退出后重新接电不应再自动常醒")
    }

    func testRepeatedTicksDoNotRepeatSystemCalls() {
        coordinator.setRequest(.auto)
        let count = controller.calls.count
        coordinator.tick()
        coordinator.tick()
        coordinator.tick()
        XCTAssertEqual(controller.calls.count, count)
    }

    func testForceRestoreCallsControllerEvenWhenAlreadyOff() {
        coordinator.forceRestore()
        XCTAssertEqual(controller.calls.count, 1)
        XCTAssertEqual(controller.calls.last?.enabled, false)
    }

    /// 低电量保护属于电源保护：手动模式直接结束，不会因为阈值变化自己回来。
    func testLowBatteryProtectionEndsManualMode() {
        coordinator.setRequest(.manual)
        source.snapshot = makeSnapshot(source: .ac, batteryPercent: 18, isCharging: false)
        coordinator.setLowBatteryThreshold(20)
        XCTAssertFalse(coordinator.state.effectiveKeepAwake, "18% 低于 20% 阈值应释放")
        XCTAssertEqual(coordinator.state.request, .none, "低电量保护结束后手动模式不再继续")
        XCTAssertEqual(coordinator.state.reason, .lowBattery(percent: 18, threshold: 20))

        coordinator.setLowBatteryThreshold(10)
        XCTAssertFalse(coordinator.state.effectiveKeepAwake, "阈值下调后已结束的模式不会自动恢复")
    }

    /// 自动模式在低电量保护后保留意愿：一旦重新开始充电就自动恢复。
    func testAutoModeKeepsIntentThroughLowBatteryProtection() {
        coordinator.setRequest(.auto)
        source.snapshot = makeSnapshot(source: .ac, batteryPercent: 18, isCharging: false)
        coordinator.tick()
        XCTAssertFalse(coordinator.state.effectiveKeepAwake)
        XCTAssertEqual(coordinator.state.request, .auto, "自动模式保留意愿")

        source.snapshot = makeSnapshot(source: .ac, batteryPercent: 30, isCharging: true)
        coordinator.tick()
        XCTAssertTrue(coordinator.state.effectiveKeepAwake, "恢复充电后自动模式自动恢复")
    }

    func testSwitchingModeReappliesScope() {
        coordinator.setRequest(.auto)
        XCTAssertEqual(controller.calls.last?.scope, .acOnly)
        coordinator.setRequest(.manual)
        XCTAssertEqual(controller.calls.count, 2, "作用范围变化时必须重新下发")
        XCTAssertEqual(controller.calls.last?.enabled, true)
        XCTAssertEqual(controller.calls.last?.scope, .anySource)
        XCTAssertEqual(coordinator.state.appliedScope, .anySource)
    }

    func testTimerMinutesAreTracked() {
        let until = clock.current.addingTimeInterval(30 * 60)
        coordinator.setRequest(.timed(minutes: 30, until: until))
        XCTAssertEqual(coordinator.state.timerMinutes, 30)
        clock.advance(30 * 60)
        coordinator.tick()
        XCTAssertNil(coordinator.state.timerMinutes)
    }

    func testStateChangeCallbackIsInvoked() {
        var received: [CoordinatorState] = []
        coordinator.onStateChange = { received.append($0) }
        coordinator.setRequest(.auto)
        coordinator.tick()
        XCTAssertGreaterThanOrEqual(received.count, 2)
        XCTAssertTrue(received.last!.effectiveKeepAwake)
    }

    func testDurationIsMeasuredFromStart() {
        coordinator.setRequest(.auto)
        clock.advance(90)
        coordinator.tick()
        let started = coordinator.state.startedAt!
        XCTAssertEqual(started.timeIntervalSince(clock.current), -90, accuracy: 0.001)
    }
}
