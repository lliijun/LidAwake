import XCTest
@testable import LidAwakeCore

final class MenuModelTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func status(keepAwake: Bool = true,
                        mode: OperatingMode = .auto,
                        reason: AwakeReason = .autoOnAC,
                        startedAt: Date? = nil,
                        pendingRestore: Bool = false,
                        lastError: String? = nil,
                        timerDeadline: Date? = nil,
                        timerMinutes: Int? = nil,
                        threshold: Int = 20) -> HelperStatus {
        HelperStatus(powerSource: .ac,
                     batteryPercent: 76,
                     isCharging: true,
                     lidClosed: true,
                     externalDisplayCount: 1,
                     systemSleepDisabled: keepAwake,
                     keepAwake: keepAwake,
                     mode: mode,
                     reason: reason,
                     startedAt: startedAt,
                     threshold: threshold,
                     timerDeadline: timerDeadline,
                     timerMinutes: timerMinutes,
                     lastError: lastError,
                     pendingRestore: pendingRestore,
                     helperVersion: "2.0")
    }

    private func context(helper: HelperAvailability = .ready,
                         status: HelperStatus?,
                         loginItem: LoginItemState = .enabled,
                         legacyPending: Bool = false) -> MenuContext {
        MenuContext(helper: helper,
                    status: status,
                    snapshot: makeSnapshot(source: .ac, batteryPercent: 76, isCharging: true, lidClosed: true, externalDisplayCount: 1),
                    loginItem: loginItem,
                    legacyPending: legacyPending,
                    rememberedThreshold: 20,
                    now: now)
    }

    func testStatusReasonAndDurationAreShown() {
        let started = now.addingTimeInterval(-3720)
        let items = MenuModelBuilder.build(context(status: status(startedAt: started)))
        let titles = items.map { $0.title }
        XCTAssertTrue(titles.contains { $0.hasPrefix("状态：常醒中") })
        XCTAssertTrue(titles.contains { $0.contains("已接电，自动模式保持合盖不睡") })
        XCTAssertTrue(titles.contains { $0.hasPrefix("已持续：1 小时 02 分") })
    }

    func testTimerRemainingIsRecomputedFromDeadline() {
        let deadline = now.addingTimeInterval(900)
        let items = MenuModelBuilder.build(context(status: status(mode: .timed,
                                                                   reason: .timed(remaining: 0),
                                                                   timerDeadline: deadline)))
        XCTAssertTrue(items.contains { $0.title.contains("剩余 15 分 00 秒") })
    }

    func testRestoreFailureShowsWarningAndRetry() {
        let items = MenuModelBuilder.build(context(status: status(keepAwake: false,
                                                                  pendingRestore: true,
                                                                  lastError: "pmset 被拒绝")))
        XCTAssertTrue(items.contains { $0.style == .warning && $0.title.contains("pmset 被拒绝") })
        XCTAssertTrue(items.contains { $0.action == .retryRestore })
    }

    func testMissingHelperOffersInstall() {
        let items = MenuModelBuilder.build(context(helper: .notInstalled, status: nil))
        XCTAssertTrue(items.contains { $0.action == .installHelper })
        XCTAssertTrue(items.contains { $0.title.contains("需要先安装特权助手") })
    }

    func testModeCheckmarks() {
        let items = MenuModelBuilder.build(context(status: status(mode: .auto)))
        let auto = items.first { $0.action == .enableAuto }
        XCTAssertEqual(auto?.isChecked, true)
        let manual = items.first { $0.action == .enableManual }
        XCTAssertEqual(manual?.isChecked, false)
    }

    func testLoginItemStateIsShownTruthfully() {
        let items = MenuModelBuilder.build(context(status: status(), loginItem: .disabledBySystem))
        let item = items.first { $0.action == .toggleLoginItem }
        XCTAssertEqual(item?.title, "登录时启动（已被系统设置关闭）")
        XCTAssertEqual(item?.isChecked, false)
    }

    func testLegacyCleanupItemAppears() {
        let items = MenuModelBuilder.build(context(status: status(), legacyPending: true))
        XCTAssertTrue(items.contains { $0.action == .cleanupLegacy })
    }

    func testThresholdSubmenuReflectsCurrentValue() {
        let items = MenuModelBuilder.build(context(status: status(threshold: 30)))
        let thresholdItem = items.first { $0.title.hasPrefix("低电量保护阈值") }
        XCTAssertEqual(thresholdItem?.title, "低电量保护阈值：30%（接电未充电时生效）")
        XCTAssertTrue(thresholdItem?.children?.contains { $0.action == .setThreshold(30) && $0.isChecked } ?? false)
    }

    func testTimerCheckmarkUsesRequestedMinutes() {
        let items = MenuModelBuilder.build(context(status: status(mode: .timed,
                                                                   reason: .timed(remaining: 1200),
                                                                   timerDeadline: now.addingTimeInterval(1200),
                                                                   timerMinutes: 30)))
        let timerItem = items.first { $0.children != nil && $0.title == "定时常醒" }
        let thirty = timerItem?.children?.first { $0.action == .startTimer(minutes: 30) }
        XCTAssertEqual(thirty?.isChecked, true)
        let sixty = timerItem?.children?.first { $0.action == .startTimer(minutes: 60) }
        XCTAssertEqual(sixty?.isChecked, false)
    }

    func testCheckReportContainsKeyFacts() {
        let lines = CheckReportBuilder.build(status: status(startedAt: now.addingTimeInterval(-60)),
                                             snapshot: makeSnapshot(source: .ac, batteryPercent: 76, isCharging: true, lidClosed: true, systemSleepDisabled: true),
                                             helper: .ready,
                                             loginItem: .enabled,
                                             threshold: 20,
                                             now: now)
        let text = lines.joined(separator: "\n")
        XCTAssertTrue(text.contains("上盖：已关闭"))
        XCTAssertTrue(text.contains("系统睡眠：已停用"))
        XCTAssertTrue(text.contains("低电量保护阈值：20%"))
        XCTAssertTrue(text.contains("已持续：1 分 00 秒"))
    }
}
