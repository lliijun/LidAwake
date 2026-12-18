import XCTest
import LidAwakeCore
@testable import LidAwakeSystem

/// 假的 pmset：记录调用，并模拟系统睡眠开关的状态变化。
final class FakePmsetRunner: CommandRunning {
    struct Invocation: Equatable {
        let executable: String
        let arguments: [String]
    }

    private(set) var invocations: [Invocation] = []
    var errorToThrow: Error?
    /// 是否真的让系统状态跟着变（false 用于模拟"命令成功但系统没变"）。
    var appliesChanges = true
    var sleepDisabled = false
    /// 读取系统状态时的返回值；nil 表示读不到。
    var reportedState: Bool?

    func run(executable: String, arguments: [String]) throws -> String {
        invocations.append(Invocation(executable: executable, arguments: arguments))
        if let errorToThrow { throw errorToThrow }
        if appliesChanges, arguments.count == 3, arguments[1] == "disablesleep" {
            sleepDisabled = (arguments[2] == "1")
            reportedState = sleepDisabled
        }
        return ""
    }
}

final class SystemSleepControllerTests: XCTestCase {
    private var runner = FakePmsetRunner()
    private var store = InMemorySleepSnapshotStore()

    override func setUp() {
        super.setUp()
        runner = FakePmsetRunner()
        store = InMemorySleepSnapshotStore()
    }

    private func makeController() -> SystemSleepController {
        SystemSleepController(runner: runner,
                              store: store,
                              sleepDisabledReader: { [weak runner] in runner?.reportedState })
    }

    func testEnableOnACOnlyUsesChargeProfile() throws {
        runner.reportedState = false
        try makeController().setKeepAwake(true, scope: .acOnly)
        XCTAssertEqual(runner.invocations.count, 1)
        XCTAssertEqual(runner.invocations.first?.executable, "/usr/bin/pmset")
        XCTAssertEqual(runner.invocations.first?.arguments, ["-c", "disablesleep", "1"])
    }

    func testEnableOnAnySourceUsesAllProfiles() throws {
        runner.reportedState = false
        try makeController().setKeepAwake(true, scope: .anySource)
        XCTAssertEqual(runner.invocations.first?.arguments, ["-a", "disablesleep", "1"])
    }

    func testEnableSavesPreviousState() throws {
        runner.reportedState = true
        try makeController().setKeepAwake(true, scope: .acOnly)
        XCTAssertEqual(store.load()?.wasDisabled, true, "必须记录接管前的系统状态")
    }

    /// 读不到原来的状态就不能保证原样恢复，因此不改动系统。
    func testEnableRefusesWhenOriginalStateCannotBeRead() {
        runner.reportedState = nil
        XCTAssertThrowsError(try makeController().setKeepAwake(true, scope: .acOnly))
        XCTAssertTrue(runner.invocations.isEmpty, "读不到原状态时不应改动系统")
        XCTAssertNil(store.load())
    }

    func testRestoreWritesBackThePreviousValue() throws {
        runner.reportedState = false
        try makeController().setKeepAwake(true, scope: .acOnly)
        XCTAssertEqual(store.load()?.wasDisabled, false)
        try makeController().setKeepAwake(false, scope: .anySource)
        XCTAssertEqual(runner.invocations.last?.arguments, ["-a", "disablesleep", "0"])
        XCTAssertNil(store.load(), "恢复成功后应清除快照")
        XCTAssertFalse(runner.sleepDisabled)
    }

    func testRestoreDoesNotClobberAnotherToolsSetting() throws {
        runner.reportedState = true
        try makeController().setKeepAwake(true, scope: .anySource)
        try makeController().setKeepAwake(false, scope: .anySource)
        XCTAssertEqual(runner.invocations.last?.arguments, ["-a", "disablesleep", "1"])
        XCTAssertTrue(runner.sleepDisabled)
    }

    /// 没有快照就说明本程序没有留下改动，恢复时不应该碰系统。
    func testRestoreWithoutSnapshotDoesNotTouchTheSystem() throws {
        let outcome = try makeController().setKeepAwake(false, scope: .anySource)
        XCTAssertEqual(outcome, .nothingToRestore)
        XCTAssertTrue(runner.invocations.isEmpty, "没有快照时不应执行任何 pmset 命令")
    }

    func testFailedCommandPropagates() {
        runner.reportedState = false
        runner.errorToThrow = SleepCommandError.commandFailed(executable: "/usr/bin/pmset", status: 1, output: "denied")
        XCTAssertThrowsError(try makeController().setKeepAwake(true, scope: .acOnly))
    }

    func testSnapshotSurvivesFailureSoLaterRestoreStillWorks() {
        runner.reportedState = false
        runner.errorToThrow = SleepCommandError.commandFailed(executable: "/usr/bin/pmset", status: 1, output: "denied")
        XCTAssertThrowsError(try makeController().setKeepAwake(true, scope: .acOnly))
        XCTAssertNotNil(store.load(), "失败时也要保留快照，便于之后恢复")
    }

    func testVerificationFailsWhenSystemDidNotChange() {
        runner.reportedState = false
        runner.appliesChanges = false
        XCTAssertThrowsError(try makeController().setKeepAwake(true, scope: .acOnly))
    }

    /// 恢复没有验证通过时必须保留快照，以便后续可靠重试。
    func testRestoreKeepsSnapshotWhenVerificationFails() throws {
        runner.reportedState = false
        try makeController().setKeepAwake(true, scope: .acOnly)
        runner.appliesChanges = false
        XCTAssertThrowsError(try makeController().setKeepAwake(false, scope: .anySource))
        XCTAssertNotNil(store.load(), "验证失败必须保留快照以便重试")
    }

    func testRestoreKeepsSnapshotWhenStateCannotBeRead() throws {
        runner.reportedState = false
        try makeController().setKeepAwake(true, scope: .acOnly)
        runner.appliesChanges = false
        runner.reportedState = nil
        XCTAssertThrowsError(try makeController().setKeepAwake(false, scope: .anySource))
        XCTAssertNotNil(store.load())
    }

    func testRestoreToSystemDefaultIgnoresSnapshot() throws {
        runner.reportedState = true
        try makeController().setKeepAwake(true, scope: .anySource)
        try makeController().restoreToSystemDefault()
        XCTAssertEqual(runner.invocations.last?.arguments, ["-a", "disablesleep", "0"])
        XCTAssertFalse(runner.sleepDisabled)
        XCTAssertNil(store.load())
    }

    func testRestoreToSystemDefaultReportsVerificationFailure() throws {
        runner.reportedState = true
        runner.appliesChanges = false
        XCTAssertThrowsError(try makeController().restoreToSystemDefault())
    }

    func testRestoreIsIdempotent() throws {
        runner.reportedState = false
        try makeController().setKeepAwake(false, scope: .anySource)
        try makeController().setKeepAwake(false, scope: .anySource)
        XCTAssertTrue(runner.invocations.isEmpty)
    }
}
