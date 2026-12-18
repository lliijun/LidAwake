import XCTest
@testable import LidAwakeCore

final class HelperSessionTests: XCTestCase {
    private var controller = FakeSleepController()
    private var source = FakeSnapshotSource(makeSnapshot(source: .ac))
    private var clock = FakeClock()
    private var coordinator: AwakeCoordinator!
    private var session: HelperSession!

    override func setUp() {
        super.setUp()
        controller = FakeSleepController()
        source = FakeSnapshotSource(makeSnapshot(source: .ac))
        clock = FakeClock()
        coordinator = AwakeCoordinator(controller: controller,
                                       snapshotProvider: { [weak source] in source?.snapshot ?? .unknown },
                                       clock: { [weak clock] in clock?.current ?? Date() },
                                       minimumRetryInterval: 0)
        session = makeSession()
    }

    private func makeSession() -> HelperSession {
        HelperSession(coordinator: coordinator) { state, snapshot in
            HelperStatus(powerSource: snapshot.source,
                         batteryPercent: snapshot.batteryPercent,
                         isCharging: snapshot.isCharging,
                         lidClosed: snapshot.lidClosed,
                         externalDisplayCount: snapshot.externalDisplayCount,
                         systemSleepDisabled: snapshot.systemSleepDisabled,
                         keepAwake: state.effectiveKeepAwake,
                         mode: state.request.mode,
                         reason: state.effectiveReason,
                         startedAt: state.startedAt,
                         threshold: state.config.lowBatteryThreshold,
                         timerDeadline: state.timerDeadline,
                         timerMinutes: state.timerMinutes,
                         lastError: state.lastError,
                         pendingRestore: state.pendingRestore,
                         helperVersion: "2.0")
        }
    }

    func testSetModeAuto() {
        let response = session.handle(request: HelperRequest(id: 1, command: .setMode, mode: .auto))
        XCTAssertTrue(response.ok)
        XCTAssertEqual(coordinator.state.request, .auto)
        XCTAssertEqual(response.status?.mode, .auto)
    }

    func testSetModeManual() {
        session.handle(request: HelperRequest(id: 1, command: .setMode, mode: .manual))
        XCTAssertEqual(coordinator.state.request, .manual)
    }

    func testStartTimerSetsDeadline() {
        let before = clock.current
        session.handle(request: HelperRequest(id: 1, command: .startTimer, minutes: 30))
        guard case .timed(let minutes, let until) = coordinator.state.request else {
            return XCTFail("应当进入定时模式")
        }
        XCTAssertEqual(minutes, 30)
        XCTAssertEqual(until.timeIntervalSince(before), 1800, accuracy: 1)
    }

    func testCancelTimerOnlyCancelsTimers() {
        session.handle(request: HelperRequest(id: 1, command: .setMode, mode: .manual))
        session.handle(request: HelperRequest(id: 2, command: .cancelTimer))
        XCTAssertEqual(coordinator.state.request, .manual, "手动模式不应被取消定时影响")

        session.handle(request: HelperRequest(id: 3, command: .startTimer, minutes: 15))
        session.handle(request: HelperRequest(id: 4, command: .cancelTimer))
        XCTAssertEqual(coordinator.state.request, .none)
    }

    func testSetThreshold() {
        session.handle(request: HelperRequest(id: 1, command: .setThreshold, threshold: 35))
        XCTAssertEqual(coordinator.state.config.lowBatteryThreshold, 35)
        XCTAssertEqual(session.currentStatus().threshold, 35)
    }

    func testInvalidCommandReturnsError() {
        let response = session.handle(request: HelperRequest(id: 9, command: .setMode, mode: .timed))
        XCTAssertFalse(response.ok)
        XCTAssertNotNil(response.error)
    }

    func testMalformedLineReturnsErrorWithoutCrashing() {
        let response = session.handle(line: Data("{ 不是 JSON".utf8))
        XCTAssertFalse(response.ok)
        XCTAssertNotNil(response.error)
    }

    /// 无法解析的消息也要尽量把请求编号带回去，客户端才能对应到具体请求。
    func testMalformedLineKeepsRequestID() {
        let response = session.handle(line: Data(#"{"id":42,"command":"????"}"#.utf8))
        XCTAssertFalse(response.ok)
        XCTAssertEqual(response.id, 42)
        XCTAssertNotNil(response.error)
    }

    func testDisconnectRestoresOnlyWhenThisSessionEnabled() {
        session.handle(request: HelperRequest(id: 1, command: .status))
        session.handleDisconnect()
        XCTAssertFalse(coordinator.state.effectiveKeepAwake)
        XCTAssertEqual(controller.calls.count, 0)

        session.handle(request: HelperRequest(id: 2, command: .setMode, mode: .auto))
        XCTAssertTrue(coordinator.state.effectiveKeepAwake)
        session.handleDisconnect()
        XCTAssertFalse(coordinator.state.effectiveKeepAwake)
        XCTAssertEqual(controller.calls.last?.enabled, false)
    }

    /// 查询连接不得因为"当前有人在常醒"就取得归属，
    /// 否则它一断开就会把别人的常醒清掉。
    func testQueryConnectionNeverOwnsKeepAwake() {
        let owner = makeSession()
        owner.handle(request: HelperRequest(id: 1, command: .setMode, mode: .auto))
        XCTAssertTrue(coordinator.state.effectiveKeepAwake)

        let observer = makeSession()
        observer.handle(request: HelperRequest(id: 2, command: .status))
        observer.handle(request: HelperRequest(id: 3, command: .ping))
        XCTAssertFalse(observer.enabledByThisSession, "查询连接不应取得归属")

        observer.handleDisconnect()
        XCTAssertTrue(coordinator.state.effectiveKeepAwake, "查询连接断开不应清掉别人的常醒")
    }

    func testRestoreCommandClearsRequest() {
        session.handle(request: HelperRequest(id: 1, command: .setMode, mode: .auto))
        session.handle(request: HelperRequest(id: 2, command: .restore))
        XCTAssertEqual(coordinator.state.request, .none)
        XCTAssertFalse(coordinator.state.effectiveKeepAwake)
    }

    func testRestoreToDefaultCommandUsesSystemDefault() {
        session.handle(request: HelperRequest(id: 1, command: .setMode, mode: .auto))
        session.handle(request: HelperRequest(id: 2, command: .restoreToDefault))
        XCTAssertEqual(controller.restoreToDefaultCalls, 1)
        XCTAssertEqual(coordinator.state.request, .none)
        XCTAssertFalse(coordinator.state.effectiveKeepAwake)
    }
}
