import Foundation

/// 启动方式。--check / --version 优先于一切单实例判定：
/// 它们只读、无副作用，而且不能因为"已经有实例在跑"而被影响。
public enum AppStartupMode: Equatable {
    /// --check：只读地汇报状态。
    case check(json: Bool)
    /// --version：打印版本号。
    case version
    /// 正常启动（菜单栏应用）。
    case interactive
}

public enum AppStartup {
    public static func mode(for arguments: [String]) -> AppStartupMode {
        if arguments.contains("--check") {
            return .check(json: arguments.contains("--json"))
        }
        if arguments.contains("--version") {
            return .version
        }
        return .interactive
    }
}
