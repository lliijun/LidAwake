import Foundation
import LidAwakeCore

/// 检查 launchd 任务状态的能力。抽成协议便于测试时替换成假实现。
public protocol LaunchctlInspecting: AnyObject {
    func isJobLoaded(label: String) -> Bool
    func isJobDisabled(label: String) -> Bool
    /// 任务当前运行的进程号；没有运行中的进程时返回 nil。
    func jobPID(label: String) -> Int32?
}

public final class LaunchctlInspector: LaunchctlInspecting {
    private let runner: CommandRunning

    public init(runner: CommandRunning = ProcessRunner()) {
        self.runner = runner
    }

    private var domain: String { "gui/\(getuid())" }

    public func isJobLoaded(label: String) -> Bool {
        (try? runner.run(executable: "/bin/launchctl", arguments: ["print", "\(domain)/\(label)"])) != nil
    }

    public func isJobDisabled(label: String) -> Bool {
        guard let output = try? runner.run(executable: "/bin/launchctl", arguments: ["print-disabled", domain]),
              !output.isEmpty else {
            return false
        }
        for line in output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.contains("\"\(label)\"") && trimmed.contains("disabled") {
                return true
            }
        }
        return false
    }

    /// 解析 launchctl print 输出里的 pid，用来判断"这个任务是不是我自己"。
    public func jobPID(label: String) -> Int32? {
        guard let output = try? runner.run(executable: "/bin/launchctl", arguments: ["print", "\(domain)/\(label)"]) else {
            return nil
        }
        for line in output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("pid = ") else { continue }
            let value = trimmed.dropFirst("pid = ".count).trimmingCharacters(in: .whitespaces)
            if let pid = Int32(value) { return pid }
        }
        return nil
    }
}

/// 登录启动项管理。默认操作 ~/Library/LaunchAgents 下的 LaunchAgent。
public final class LaunchAgentManager {
    private let directory: URL
    private let fileManager: FileManager
    private let inspector: LaunchctlInspecting
    private let runner: CommandRunning
    private let label: String

    public init(directory: URL? = nil,
                fileManager: FileManager = .default,
                inspector: LaunchctlInspecting,
                runner: CommandRunning = ProcessRunner(),
                label: String = LaunchAgentSpec.label) {
        if let directory {
            self.directory = directory
        } else {
            let base = fileManager.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            self.directory = base.appendingPathComponent("LaunchAgents", isDirectory: true)
        }
        self.fileManager = fileManager
        self.inspector = inspector
        self.runner = runner
        self.label = label
    }

    public var plistURL: URL {
        directory.appendingPathComponent("\(label).plist")
    }

    private var domain: String { "gui/\(getuid())" }

    /// 真实状态：plist 是否存在、指向的应用是否还在、是否被系统设置禁用。
    ///
    /// 2.0 以"任务是否已加载"当作"是否已启用"，于是老 plist 存在但没加载时显示"未启用"，
    /// 用户一点又立刻 bootstrap 出第二个进程（多一个闪电的根因）。
    /// 2.0.1 改成：plist 在 = 已预约下次登录 = 已启用；加载与否只影响本次会话。
    public func state() -> LoginItemState {
        guard fileManager.fileExists(atPath: plistURL.path) else { return .disabled }
        if let executable = readExecutablePath(), !fileManager.isExecutableFile(atPath: executable) {
            return .brokenPath
        }
        // 系统设置里被禁用的任务，即使 plist 还在也不会被 launchd 启动。
        if inspector.isJobDisabled(label: label) { return .disabledBySystem }
        return .enabled
    }

    /// 只预约"下次登录时启动"。
    ///
    /// 写入 plist 并清除系统禁用标记，但**绝不**在这里 bootstrap：
    /// RunAtLoad + bootstrap 会立刻拉起第二个进程（2.0 的"多一个闪电"）。
    /// ~/Library/LaunchAgents 里的 plist 下次登录时会被 launchd 自动加载并运行，
    /// 所以"预约"不需要任何立即加载的动作。重复调用是幂等的。
    public func enable(executablePath: String) throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try LaunchAgentSpec.plistData(executablePath: executablePath, label: label).write(to: plistURL, options: .atomic)
        // 系统设置里被禁用的任务不擅自覆盖：只修正 plist 的指向，等用户在系统设置里打开。
        guard !inspector.isJobDisabled(label: label) else { return }
        // 清掉残留的禁用标记，保证下次登录 launchd 真的会把任务跑起来。
        _ = try? runner.run(executable: "/bin/launchctl", arguments: ["enable", "\(domain)/\(label)"])
    }

    /// 关闭：清理自己的预约（删除 plist），并卸载本次会话里已加载的同名任务。
    public func disable() {
        if inspector.isJobLoaded(label: label) {
            // 只有当这个任务不是当前进程时才 bootout，否则会把正在运行的自己杀掉。
            let pid = inspector.jobPID(label: label)
            if pid == nil || pid != getpid() {
                _ = try? runner.run(executable: "/bin/launchctl", arguments: ["bootout", "\(domain)/\(label)"])
            }
        }
        try? fileManager.removeItem(at: plistURL)
    }

    /// plist 记录的可执行路径与当前副本不一致（指向了另一个副本，例如旧版留下的）。
    public func pointsToOtherCopy(executablePath: String) -> Bool {
        guard let recorded = readExecutablePath() else { return false }
        return recorded != executablePath
    }

    /// 读取 plist 中记录的可执行路径。
    public func readExecutablePath() -> String? {
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dictionary = plist as? [String: Any],
              let arguments = dictionary["ProgramArguments"] as? [String],
              let first = arguments.first else {
            return nil
        }
        return first
    }
}
