import XCTest
@testable import LidAwakeCore

/// --check / --version 必须在单实例判定之前生效，不能被"已经有实例在跑"影响。
final class AppStartupTests: XCTestCase {
    func testCheckMode() {
        XCTAssertEqual(AppStartup.mode(for: ["--check"]), .check(json: false))
        XCTAssertEqual(AppStartup.mode(for: ["--check", "--json"]), .check(json: true))
    }

    func testVersionMode() {
        XCTAssertEqual(AppStartup.mode(for: ["--version"]), .version)
    }

    func testCheckWinsOverVersion() {
        XCTAssertEqual(AppStartup.mode(for: ["--version", "--check"]), .check(json: false))
    }

    func testInteractiveByDefault() {
        XCTAssertEqual(AppStartup.mode(for: []), .interactive)
    }
}
