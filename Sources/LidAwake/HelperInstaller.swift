import Foundation
import LidAwakeSystem

enum InstallError: LocalizedError {
    case missingResources
    case helperMissing(String)

    public var errorDescription: String? {
        switch self {
        case .missingResources:
            return "应用包内缺少安装脚本或特权助手，请用 ./build.sh 重新构建后再安装。"
        case .helperMissing(let detail):
            return detail
        }
    }
}

/// 特权助手的安装与卸载。
///
/// 只做两件事：
/// 1. 用固定的脚本、固定的可执行文件路径执行一次（需要一次管理员授权）；
/// 2. 卸载时清理固定路径下的文件。
/// 不接受任何外部输入拼接命令。
enum HelperInstaller {
    struct Resources {
        var installScript: URL
        var uninstallScript: URL
        var helperBinary: URL
        var launchDaemonPlist: URL
    }

    static func resources() -> Resources? {
        guard let directory = Bundle.main.resourceURL else { return nil }
        return Resources(installScript: directory.appendingPathComponent("install-helper.sh"),
                         uninstallScript: directory.appendingPathComponent("uninstall-helper.sh"),
                         helperBinary: directory.appendingPathComponent("lidawake-helper"),
                         launchDaemonPlist: directory.appendingPathComponent("local.lidawake.mac.helper.plist"))
    }

    /// 是否已经安装过（不修改任何东西）。
    static func isInstalled(fileManager: FileManager = .default) -> Bool {
        fileManager.fileExists(atPath: HelperPaths.installedHelperPath) &&
        fileManager.fileExists(atPath: HelperPaths.launchDaemonPlistPath)
    }

    static func install() throws {
        guard let resources = resources() else { throw InstallError.missingResources }
        guard FileManager.default.fileExists(atPath: resources.installScript.path) else {
            throw InstallError.missingResources
        }
        guard FileManager.default.fileExists(atPath: resources.helperBinary.path) else {
            throw InstallError.missingResources
        }
        let command = "/bin/sh " + shellQuote(resources.installScript.path)
        try runWithAdministratorPrivileges(command)
    }

    static func uninstall() throws {
        guard let resources = resources() else { throw InstallError.missingResources }
        guard FileManager.default.fileExists(atPath: resources.uninstallScript.path) else {
            throw InstallError.missingResources
        }
        let command = "/bin/sh " + shellQuote(resources.uninstallScript.path)
        try runWithAdministratorPrivileges(command)
    }

    /// 给终端用户的等价命令（不代劳提权）。
    static func manualInstallCommand() -> String? {
        guard let resources = resources() else { return nil }
        return "sudo /bin/sh " + shellQuote(resources.installScript.path)
    }

    static func manualUninstallCommand() -> String? {
        guard let resources = resources() else { return nil }
        return "sudo /bin/sh " + shellQuote(resources.uninstallScript.path)
    }

    private static func runWithAdministratorPrivileges(_ command: String) throws {
        let script = "do shell script \"\(escapeAppleScript(command))\" with administrator privileges"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let detail = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw InstallError.helperMissing(detail.isEmpty ? "管理员授权或安装过程失败（退出码 \(process.terminationStatus)）。" : detail)
        }
    }

    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func escapeAppleScript(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}
