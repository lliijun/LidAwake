import XCTest
@testable import LidAwakeCore

final class PolicyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let config = PolicyConfig(lowBatteryThreshold: 20)

    func testAutoModeKeepsAwakeOnAC() {
        let decision = PolicyEngine.decide(request: .auto,
                                          snapshot: makeSnapshot(source: .ac),
                                          config: config,
                                          now: now)
        XCTAssertTrue(decision.keepAwake)
        XCTAssertEqual(decision.reason, .autoOnAC)
    }

    func testAutoModeReleasesOnBattery() {
        let decision = PolicyEngine.decide(request: .auto,
                                          snapshot: makeSnapshot(source: .battery, batteryPercent: 90, isCharging: false),
                                          config: config,
                                          now: now)
        XCTAssertFalse(decision.keepAwake)
        XCTAssertEqual(decision.reason, .powerUnplugged)
    }

    /// 拔电时所有模式一律释放：电量再高也不例外。
    func testUnplugReleasesInEveryMode() {
        let requests: [AwakeRequest] = [.auto, .manual, .timed(minutes: 30, until: now.addingTimeInterval(1800))]
        for request in requests {
            let decision = PolicyEngine.decide(request: request,
                                              snapshot: makeSnapshot(source: .battery, batteryPercent: 99, isCharging: false),
                                              config: config,
                                              now: now)
            XCTAssertFalse(decision.keepAwake, "\(request.mode) 在拔电时必须释放")
            XCTAssertEqual(decision.reason, .powerUnplugged)
        }
    }

    func testUnknownPowerNeverKeepsAwake() {
        for request in [AwakeRequest.auto, .manual, .timed(minutes: 10, until: now.addingTimeInterval(600))] {
            let decision = PolicyEngine.decide(request: request,
                                              snapshot: makeSnapshot(source: .unknown, batteryPercent: nil, isCharging: nil),
                                              config: config,
                                              now: now)
            XCTAssertFalse(decision.keepAwake, "未知供电必须按最保守处理")
            XCTAssertEqual(decision.reason, .powerUnknown)
        }
    }

    func testLowBatteryBoundaryOnlyAppliesWhenNotCharging() {
        let exactly = makeSnapshot(source: .ac, batteryPercent: 20, isCharging: false)
        let below = makeSnapshot(source: .ac, batteryPercent: 19, isCharging: false)
        let above = makeSnapshot(source: .ac, batteryPercent: 21, isCharging: false)
        let charging = makeSnapshot(source: .ac, batteryPercent: 5, isCharging: true)
        let unknownCharging = makeSnapshot(source: .ac, batteryPercent: 5, isCharging: nil)

        XCTAssertEqual(PolicyEngine.decide(request: .manual, snapshot: exactly, config: config, now: now).reason,
                       .lowBattery(percent: 20, threshold: 20))
        XCTAssertEqual(PolicyEngine.decide(request: .manual, snapshot: below, config: config, now: now).reason,
                       .lowBattery(percent: 19, threshold: 20))
        XCTAssertTrue(PolicyEngine.decide(request: .manual, snapshot: above, config: config, now: now).keepAwake)
        XCTAssertTrue(PolicyEngine.decide(request: .manual, snapshot: charging, config: config, now: now).keepAwake,
                      "正在充电时不应因低电量释放")
        XCTAssertEqual(PolicyEngine.decide(request: .manual, snapshot: unknownCharging, config: config, now: now).reason,
                       .lowBattery(percent: 5, threshold: 20),
                       "无法确认在充电时按保护处理")
    }

    func testTimerNotExpiredKeepsAwake() {
        let until = now.addingTimeInterval(60 * 30)
        let decision = PolicyEngine.decide(request: .timed(minutes: 30, until: until),
                                          snapshot: makeSnapshot(source: .ac),
                                          config: config,
                                          now: now)
        XCTAssertTrue(decision.keepAwake)
        XCTAssertEqual(decision.reason, .timed(remaining: 60 * 30))
    }

    func testTimerExpiredReleases() {
        let until = now.addingTimeInterval(-1)
        let decision = PolicyEngine.decide(request: .timed(minutes: 30, until: until),
                                          snapshot: makeSnapshot(source: .ac),
                                          config: config,
                                          now: now)
        XCTAssertFalse(decision.keepAwake)
        XCTAssertEqual(decision.reason, .timerExpired)
    }

    func testNoRequestIsIdle() {
        let decision = PolicyEngine.decide(request: .none,
                                          snapshot: makeSnapshot(source: .ac),
                                          config: config,
                                          now: now)
        XCTAssertFalse(decision.keepAwake)
        XCTAssertEqual(decision.reason, .idle)
    }

    func testThresholdIsClampedToAllowedRange() {
        XCTAssertEqual(PolicyConfig(lowBatteryThreshold: 0).lowBatteryThreshold, 5)
        XCTAssertEqual(PolicyConfig(lowBatteryThreshold: 100).lowBatteryThreshold, 50)
        XCTAssertEqual(PolicyConfig(lowBatteryThreshold: 30).lowBatteryThreshold, 30)
    }
}
