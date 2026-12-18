import Foundation

/// 特权助手相关的固定路径。集中在这里便于审阅。
public enum HelperPaths {
    public static let launchDaemonLabel = "local.lidawake.mac.helper"
    public static let socketPath = "/var/run/lidawake-helper.sock"
    public static let installDirectory = "/Library/Application Support/LidAwake"
    public static let installedHelperPath = installDirectory + "/lidawake-helper"
    public static let launchDaemonPlistPath = "/Library/LaunchDaemons/" + launchDaemonLabel + ".plist"
    public static let stateDirectory = "/var/db/LidAwake"
    public static let stateFilePath = stateDirectory + "/helper-state.json"
    public static let snapshotFilePath = stateDirectory + "/sleep-snapshot.json"
}
