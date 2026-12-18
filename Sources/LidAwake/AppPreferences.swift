import Foundation
import LidAwakeCore

/// 应用自身的少量偏好（用户级，不触碰系统设置）。
final class AppPreferences {
    private let defaults: UserDefaults

    private enum Key {
        static let threshold = "lidawake.lowBatteryThreshold"
        static let legacyChecked = "lidawake.legacyChecked"
        static let prefersAutoMode = "lidawake.prefersAutoMode"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var lowBatteryThreshold: Int {
        get {
            let raw = defaults.integer(forKey: Key.threshold)
            guard defaults.object(forKey: Key.threshold) != nil else {
                return PolicyConfig.defaultLowBatteryThreshold
            }
            return PolicyConfig.clampThreshold(raw)
        }
        set {
            defaults.set(PolicyConfig.clampThreshold(newValue), forKey: Key.threshold)
        }
    }

    /// 用户是否希望"自动模式"在应用重新启动（例如重新登录）后继续生效。
    /// 用户手动关闭常醒时会被清除，因此不会在下次登录时又打开。
    var prefersAutoMode: Bool {
        get { defaults.bool(forKey: Key.prefersAutoMode) }
        set { defaults.set(newValue, forKey: Key.prefersAutoMode) }
    }

    var hasCheckedLegacy: Bool {
        get { defaults.bool(forKey: Key.legacyChecked) }
        set { defaults.set(newValue, forKey: Key.legacyChecked) }
    }
}

/// 1.0 版本留下的恢复记录。
enum LegacyMigration {
    static var legacyDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LidAwake", isDirectory: true)
    }

    static var legacyMarker: URL {
        legacyDirectory.appendingPathComponent("restore-sleep")
    }

    static func hasLegacyMarker(fileManager: FileManager = .default) -> Bool {
        fileManager.fileExists(atPath: legacyMarker.path)
    }

    /// 只有在系统睡眠已经恢复之后才清理记录。
    static func clearLegacyMarker(fileManager: FileManager = .default) throws {
        if fileManager.fileExists(atPath: legacyMarker.path) {
            try fileManager.removeItem(at: legacyMarker)
        }
        let contents = (try? fileManager.contentsOfDirectory(atPath: legacyDirectory.path)) ?? []
        if contents.isEmpty {
            try? fileManager.removeItem(at: legacyDirectory)
        }
    }
}
