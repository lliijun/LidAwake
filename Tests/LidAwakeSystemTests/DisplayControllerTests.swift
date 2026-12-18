import XCTest
import LidAwakeCore
@testable import LidAwakeSystem

final class DisplayControllerTests: XCTestCase {
    private var runner = FakeCommandRunner()
    private var wakeCount = 0
    private var controller: DisplayController!

    override func setUp() {
        super.setUp()
        runner = FakeCommandRunner()
        wakeCount = 0
        controller = DisplayController(runner: runner, wakeDisplay: { [weak self] in
            self?.wakeCount += 1
            return true
        })
    }

    private func snapshot(lidClosed: Bool, externalDisplays: Int = 0) -> PowerSnapshot {
        PowerSnapshot(source: .ac,
                      batteryPercent: 90,
                      isCharging: true,
                      lidClosed: lidClosed,
                      systemSleepDisabled: true,
                      externalDisplayCount: externalDisplays)
    }

    func testFirstObservationDoesNothing() {
        XCTAssertFalse(controller.update(snapshot: snapshot(lidClosed: false), keepAwakeActive: true))
        XCTAssertTrue(runner.invocations.isEmpty)
    }

    func testClosingLidWithoutExternalDisplayTurnsInternalDisplayOff() {
        controller.update(snapshot: snapshot(lidClosed: false), keepAwakeActive: true)
        XCTAssertTrue(controller.update(snapshot: snapshot(lidClosed: true), keepAwakeActive: true))
        XCTAssertEqual(runner.invocations.count, 1)
        XCTAssertEqual(runner.invocations.first?.executable, "/usr/bin/pmset")
        XCTAssertEqual(runner.invocations.first?.arguments, ["displaysleepnow"])
    }

    func testClosingLidWithExternalDisplayLeavesItToMacOS() {
        controller.update(snapshot: snapshot(lidClosed: false, externalDisplays: 1), keepAwakeActive: true)
        XCTAssertFalse(controller.update(snapshot: snapshot(lidClosed: true, externalDisplays: 1), keepAwakeActive: true))
        XCTAssertTrue(runner.invocations.isEmpty, "有外接显示器时交给 macOS 自己处理")
    }

    /// 关屏逻辑只在本程序正在常醒时生效。
    func testDoesNothingWhenNotKeepingAwake() {
        controller.update(snapshot: snapshot(lidClosed: false), keepAwakeActive: false)
        XCTAssertFalse(controller.update(snapshot: snapshot(lidClosed: true), keepAwakeActive: false))
        XCTAssertTrue(runner.invocations.isEmpty)
        XCTAssertEqual(wakeCount, 0)
    }

    func testOpeningLidWakesTheDisplay() {
        controller.update(snapshot: snapshot(lidClosed: true), keepAwakeActive: true)
        XCTAssertTrue(controller.update(snapshot: snapshot(lidClosed: false), keepAwakeActive: true))
        XCTAssertEqual(wakeCount, 1)
        XCTAssertTrue(runner.invocations.isEmpty, "开盖不需要执行外部命令")
    }

    func testNoRepeatedActionWithoutStateChange() {
        controller.update(snapshot: snapshot(lidClosed: false), keepAwakeActive: true)
        XCTAssertFalse(controller.update(snapshot: snapshot(lidClosed: false), keepAwakeActive: true))
        XCTAssertTrue(runner.invocations.isEmpty)
    }
}
