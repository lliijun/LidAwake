import XCTest
import LidAwakeCore
@testable import LidAwakeSystem

/// 假的命令执行器：只记录调用，不真的执行 launchctl。
final class FakeCommandRunner: CommandRunning {
    struct Invocation: Equatable {
        let executable: String
        let arguments: [String]
    }

    private(set) var invocations: [Invocation] = []
    var errorToThrow: Error?

    func reset() {
        invocations.removeAll()
    }

    func run(executable: String, arguments: [String]) throws -> String {
        invocations.append(Invocation(executable: executable, arguments: arguments))
        if let errorToThrow { throw errorToThrow }
        return ""
    }
}

final class FakeInspector: LaunchctlInspecting {
    var loaded = false
    var disabled = false
    /// 已加载任务的进程号；nil 表示没有运行中的进程。
    var pid: Int32?

    func isJobLoaded(label: String) -> Bool { loaded }
    func isJobDisabled(label: String) -> Bool { disabled }
    func jobPID(label: String) -> Int32? { pid }
}

final class LaunchAgentManagerTests: XCTestCase {
    private var directory: URL!
    private var inspector = FakeInspector()
    private var runner = FakeCommandRunner()

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lidawake-tests-\(UUID().uuidString)", isDirectory: true)
        inspector = FakeInspector()
        runner = FakeCommandRunner()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
        try super.tearDownWithError()
    }

    private func makeManager() -> LaunchAgentManager {
        LaunchAgentManager(directory: directory,
                           inspector: inspector,
                           runner: runner)
    }

    func testStateIsDisabledWithoutPlist() {
        XCTAssertEqual(makeManager().state(), .disabled)
    }

    /// 2.0.1：启用只预约下次登录，**不能** bootstrap。
    func testEnableOnlySchedulesNextLoginAndNeverBootstraps() throws {
        let manager = makeManager()
        try manager.enable(executablePath: "/tmp/合盖常醒.app/Contents/MacOS/LidAwake")
        XCTAssertTrue(FileManager.default.fileExists(atPath: manager.plistURL.path))
        XCTAssertFalse(runner.invocations.contains { $0.arguments.first == "bootstrap" },
                       "bootstrap + RunAtLoad 会立刻拉起第二个进程（多一个闪电的根因）")
        XCTAssertTrue(runner.invocations.contains { $0.arguments.first == "enable" },
                      "要清掉系统禁用标记，保证下次登录真的会被启动")
        XCTAssertEqual(manager.readExecutablePath(), "/tmp/合盖常醒.app/Contents/MacOS/LidAwake")
    }

    /// 重复开关幂等：再写一次同样的 plist，结果不变，也不会多出任何启动动作。
    func testEnableIsIdempotent() throws {
        let manager = makeManager()
        try manager.enable(executablePath: "/bin/ls")
        let first = try Data(contentsOf: manager.plistURL)
        try manager.enable(executablePath: "/bin/ls")
        let second = try Data(contentsOf: manager.plistURL)
        XCTAssertEqual(first, second)
        XCTAssertFalse(runner.invocations.contains { $0.arguments.first == "bootstrap" })
        XCTAssertEqual(manager.state(), .enabled)
    }

    /// 旧 plist 存在但任务没加载时，必须显示"已启用（已预约）"，而不是"未启用"。
    func testStateTreatsExistingPlistAsScheduledEvenWhenNotLoaded() throws {
        let manager = makeManager()
        try manager.enable(executablePath: "/bin/ls")
        inspector.loaded = false
        inspector.disabled = false
        XCTAssertEqual(manager.state(), .enabled)
    }

    func testStateIsEnabledWhenJobLoaded() throws {
        let manager = makeManager()
        try manager.enable(executablePath: "/bin/ls")
        inspector.loaded = true
        XCTAssertEqual(manager.state(), .enabled)
    }

    func testStateReportsSystemDisabled() throws {
        let manager = makeManager()
        try manager.enable(executablePath: "/bin/ls")
        inspector.loaded = false
        inspector.disabled = true
        XCTAssertEqual(manager.state(), .disabledBySystem)
    }

    func testStateReportsBrokenPath() throws {
        let manager = makeManager()
        try manager.enable(executablePath: "/nonexistent/合盖常醒.app/Contents/MacOS/LidAwake")
        inspector.loaded = true
        XCTAssertEqual(manager.state(), .brokenPath)
    }

    func testDisableRemovesPlist() {
        let manager = makeManager()
        try? manager.enable(executablePath: "/bin/ls")
        manager.disable()
        XCTAssertFalse(FileManager.default.fileExists(atPath: manager.plistURL.path))
        XCTAssertEqual(manager.state(), .disabled)
    }

    /// 关闭时不能把正在运行的自己（登录启动拉起的那个实例）一起 bootout 掉。
    func testDisableDoesNotBootOutTheRunningInstanceItself() throws {
        let manager = makeManager()
        try manager.enable(executablePath: "/bin/ls")
        inspector.loaded = true
        inspector.pid = getpid()
        manager.disable()
        XCTAssertFalse(runner.invocations.contains { $0.arguments.first == "bootout" })
        XCTAssertFalse(FileManager.default.fileExists(atPath: manager.plistURL.path))
    }

    /// 别的实例留下的已加载任务要一起卸载掉，避免它继续占着图标。
    func testDisableBootsOutLoadedJobOfAnotherInstance() throws {
        let manager = makeManager()
        try manager.enable(executablePath: "/bin/ls")
        inspector.loaded = true
        inspector.pid = getpid() + 1
        manager.disable()
        XCTAssertTrue(runner.invocations.contains { $0.arguments.first == "bootout" })
        XCTAssertFalse(FileManager.default.fileExists(atPath: manager.plistURL.path))
    }

    /// 旧版留下的 plist 可能指向另一个副本：要能识别出来。
    func testDetectsPlistPointingToAnotherCopy() throws {
        let manager = makeManager()
        try manager.enable(executablePath: "/tmp/旧副本.app/Contents/MacOS/LidAwake")
        XCTAssertTrue(manager.pointsToOtherCopy(executablePath: "/tmp/当前副本.app/Contents/MacOS/LidAwake"))
        XCTAssertFalse(manager.pointsToOtherCopy(executablePath: "/tmp/旧副本.app/Contents/MacOS/LidAwake"))
    }

    /// 修正：把 plist 改写成当前副本，并且不覆盖系统设置里的禁用状态。
    func testEnableFixesPointerWithoutOverridingSystemDisabled() throws {
        let manager = makeManager()
        try manager.enable(executablePath: "/tmp/旧副本.app/Contents/MacOS/LidAwake")
        runner.reset()
        inspector.disabled = true
        try manager.enable(executablePath: "/bin/ls")
        XCTAssertEqual(manager.readExecutablePath(), "/bin/ls")
        XCTAssertFalse(runner.invocations.contains { $0.arguments.first == "enable" },
                       "系统禁用状态下不能擅自 launchctl enable")
        XCTAssertEqual(manager.state(), .disabledBySystem)
    }

    func testDefaultDirectoryIsUserLaunchAgents() {
        // 只断言默认值，不写入：测试全程不触碰真实的 ~/Library/LaunchAgents。
        let manager = LaunchAgentManager(inspector: inspector, runner: runner)
        XCTAssertTrue(manager.plistURL.path.hasSuffix("Library/LaunchAgents/\(LaunchAgentSpec.label).plist"))
        XCTAssertNotEqual(manager.plistURL.path, makeManager().plistURL.path,
                          "测试必须使用独立的临时目录，不能写到真实的登录项目录")
    }
}
