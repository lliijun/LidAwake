import XCTest
@testable import LidAwakeSystem

/// 单实例相关测试。全部使用临时目录，不碰真实系统，也不连真实助手。
final class SingleInstanceTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lidawake-instance-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
        try super.tearDownWithError()
    }

    private func lockURL() -> URL {
        directory.appendingPathComponent("instance.lock")
    }

    /// 第一个实例是主实例；第二个（不同副本）是重复实例，并且要给主实例留请求。
    func testSecondInstanceBecomesDuplicateAndRequestsActivation() throws {
        let activation = ActivationRequestStore(directory: directory)
        let first = SingleInstance.decide(lockURL: lockURL(), activation: activation)
        guard case .run(let lease) = first else {
            return XCTFail("第一个实例应当是主实例")
        }
        XCTAssertEqual(lease.role, .primary)

        let second = SingleInstance.decide(lockURL: lockURL(), activation: activation)
        guard case .exitDuplicate = second else {
            return XCTFail("第二个实例应当被判定为重复实例")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: activation.requestURL.path),
                      "重复实例必须留下【把我显示出来】的请求")
    }

    /// 锁不可用时绝不能放行第二个主实例。
    func testLockFailureAbortsInsteadOfRunningASecondPrimary() throws {
        // 用一个普通文件挡住目录，让建目录失败，模拟锁不可用。
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let blocker = directory.appendingPathComponent("blocker")
        try Data("x".utf8).write(to: blocker)
        let activation = ActivationRequestStore(directory: directory)
        let decision = SingleInstance.decide(lockURL: blocker.appendingPathComponent("instance.lock"),
                                             activation: activation)
        guard case .abort = decision else {
            return XCTFail("锁不可用时必须中止，不能当主实例")
        }
    }

    /// 锁与安装路径无关：不同路径的副本共用同一把锁，只会有一个图标。
    func testLockLocationDoesNotDependOnApplicationPath() {
        XCTAssertTrue(InstancePaths.lockURL.path.hasSuffix("LidAwake/instance.lock"))
        XCTAssertFalse(InstancePaths.lockURL.path.contains(".app"),
                       "锁不能放在应用包路径里，否则不同副本会各拿一把锁")
    }

    /// 激活请求只能被消费一次，避免反复弹菜单。
    func testActivationRequestIsConsumedOnlyOnce() {
        let activation = ActivationRequestStore(directory: directory)
        XCTAssertFalse(activation.consumeActivationRequest())
        activation.requestActivation()
        XCTAssertTrue(activation.consumeActivationRequest())
        XCTAssertFalse(activation.consumeActivationRequest())
    }
}
