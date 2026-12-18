import XCTest
@testable import LidAwakeCore

final class LaunchAgentSpecTests: XCTestCase {
    func testPlistContainsLabelAndPath() throws {
        let data = LaunchAgentSpec.plistData(executablePath: "/Applications/合盖常醒.app/Contents/MacOS/LidAwake")
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("<string>\(LaunchAgentSpec.label)</string>"))
        XCTAssertTrue(text.contains("/Applications/合盖常醒.app/Contents/MacOS/LidAwake"))
        XCTAssertTrue(text.contains("<key>RunAtLoad</key>"))

        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        XCTAssertEqual(plist?["Label"] as? String, LaunchAgentSpec.label)
        let arguments = plist?["ProgramArguments"] as? [String]
        XCTAssertEqual(arguments?.first, "/Applications/合盖常醒.app/Contents/MacOS/LidAwake")
    }

    func testSpecialCharactersAreEscaped() throws {
        let data = LaunchAgentSpec.plistData(executablePath: "/tmp/a&b<c>.app/Contents/MacOS/LidAwake")
        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        let arguments = plist?["ProgramArguments"] as? [String]
        XCTAssertEqual(arguments?.first, "/tmp/a&b<c>.app/Contents/MacOS/LidAwake")
    }
}
