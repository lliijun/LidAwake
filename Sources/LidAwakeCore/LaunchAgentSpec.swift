import Foundation

/// 登录启动项的 LaunchAgent 规格（纯函数，便于测试）。
public enum LaunchAgentSpec {
    public static let label = "local.lidawake.mac.autostart"

    public static func plistData(executablePath: String, label: String = LaunchAgentSpec.label) -> Data {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(label)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(escape(executablePath))</string>
            </array>
            <key>RunAtLoad</key>
            <true/>
            <key>KeepAlive</key>
            <false/>
            <key>ProcessType</key>
            <string>Interactive</string>
            <key>LimitLoadToSessionType</key>
            <string>Aqua</string>
        </dict>
        </plist>
        """
        return Data(xml.utf8)
    }

    /// plist 里的 XML 文本需要转义 & < >。
    private static func escape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}

/// 登录启动项的真实状态。
public enum LoginItemState: String, Sendable, Equatable {
    /// 未启用。
    case disabled
    /// 已启用且已加载。
    case enabled
    /// 用户在系统设置里关闭了（plist 仍在，但任务被禁用）。
    case disabledBySystem
    /// plist 指向的应用已不存在。
    case brokenPath

    public var displayName: String {
        switch self {
        case .disabled: return "未启用"
        case .enabled: return "已启用"
        case .disabledBySystem: return "已被系统设置关闭"
        case .brokenPath: return "启动项指向的应用已不存在"
        }
    }
}
