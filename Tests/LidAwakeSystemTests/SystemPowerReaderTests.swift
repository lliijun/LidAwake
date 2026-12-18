import XCTest
import LidAwakeCore
@testable import LidAwakeSystem

/// 只读系统读取的冒烟测试：不修改任何系统状态。
final class SystemPowerReaderTests: XCTestCase {
    func testReadProducesAConsistentSnapshot() {
        let reader = SystemPowerReader()
        let snapshot = reader.read()
        XCTAssertTrue([PowerSource.ac, .battery, .unknown].contains(snapshot.source))
        if let percent = snapshot.batteryPercent {
            XCTAssertTrue((0...100).contains(percent), "电量百分比应在 0...100 之间")
        }
        XCTAssertGreaterThanOrEqual(snapshot.externalDisplayCount, 0)
    }

    func testSleepDisabledIsConsistentBetweenSnapshotAndDirectRead() {
        let reader = SystemPowerReader()
        let snapshot = reader.read()
        if let direct = reader.readSleepDisabled() {
            XCTAssertEqual(snapshot.systemSleepDisabled, direct)
        }
    }

    func testPowerSourceIsNeverUnknownWhenSystemReportsIt() {
        let reader = SystemPowerReader()
        let source = reader.readPowerSource()
        if source == .unknown {
            // 只有在系统确实读不到时才允许 unknown。
            XCTAssertNil(reader.readBattery().percent)
        }
    }
}
