import Foundation
import IOKit.pwr_mgt
import LidAwakeCore

/// 内屏开合行为：合盖且没有外接显示器时让内屏休眠，开盖时唤醒屏幕。
///
/// 只有"本程序正在常醒"时才生效：否则不应该由本程序去干预内屏。
public final class DisplayController {
    private let runner: CommandRunning
    private let wakeDisplay: () -> Bool
    private var lastLidClosed: Bool?

    public init(runner: CommandRunning = ProcessRunner(),
                wakeDisplay: @escaping () -> Bool = DisplayController.wakeScreen) {
        self.runner = runner
        self.wakeDisplay = wakeDisplay
    }

    /// 开盖时请求唤醒屏幕（用户活动断言）。
    public static func wakeScreen() -> Bool {
        var assertion: IOPMAssertionID = 0
        let result = IOPMAssertionDeclareUserActivity("合盖常醒：开盖唤醒屏幕" as CFString,
                                                    kIOPMUserActiveLocal,
                                                    &assertion)
        return result == kIOReturnSuccess
    }

    /// 返回是否执行了动作（用于测试与日志）。
    /// keepAwakeActive 表示"本程序当前正在保持常醒"。
    @discardableResult
    public func update(snapshot: PowerSnapshot, keepAwakeActive: Bool) -> Bool {
        let closed = snapshot.lidClosed
        defer { lastLidClosed = closed }
        guard let previous = lastLidClosed else { return false }
        guard previous != closed else { return false }
        guard keepAwakeActive else { return false }
        if closed {
            // 合盖且没有外接显示器：让内屏休眠（系统本身不睡）。
            guard snapshot.externalDisplayCount == 0 else { return false }
            do {
                try runner.run(executable: "/usr/bin/pmset", arguments: ["displaysleepnow"])
                return true
            } catch {
                return false
            }
        }
        // 开盖：请求唤醒屏幕。
        return wakeDisplay()
    }
}
