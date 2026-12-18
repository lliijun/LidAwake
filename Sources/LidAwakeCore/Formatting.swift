import Foundation

/// 时长格式化，菜单与日志共用。
public enum DurationText {
    public static func format(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds.rounded()))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d 小时 %02d 分", hours, minutes)
        }
        if minutes > 0 {
            return String(format: "%d 分 %02d 秒", minutes, secs)
        }
        return String(format: "%d 秒", secs)
    }
}
