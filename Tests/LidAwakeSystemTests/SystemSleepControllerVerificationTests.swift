import XCTest
import LidAwakeCore
@testable import LidAwakeSystem

/// 验证"读不到实际状态就算失败"的语义。
final class SystemSleepControllerVerificationTests: XCTestCase {
    private func makeController(runner: FakePmsetRunner, store: SleepSnapshotStore) -> SystemSleepController {
        SystemSleepController(runner: runner,
                              store: store,
                              sleepDisabledReader: { runner.reportedState })
    }

    /// 启用时读不到实际状态，必须报错，不能静默通过。
    func testEnableFailsWhenVerificationCannotBeRead() throws {
        let runner = FakePmsetRunner()
        let store = InMemorySleepSnapshotStore()
        try store.save(SleepSnapshot(wasDisabled: false))
        runner.appliesChanges = false
        runner.reportedState = nil
        XCTAssertThrowsError(try makeController(runner: runner, store: store).setKeepAwake(true, scope: .acOnly))
    }

    /// 恢复为系统默认值时读不到实际状态，同样必须报错。
    func testRestoreToDefaultFailsWhenVerificationCannotBeRead() throws {
        let runner = FakePmsetRunner()
        let store = InMemorySleepSnapshotStore()
        try store.save(SleepSnapshot(wasDisabled: true))
        runner.appliesChanges = false
        runner.reportedState = nil
        XCTAssertThrowsError(try makeController(runner: runner, store: store).restoreToSystemDefault())
    }
}
