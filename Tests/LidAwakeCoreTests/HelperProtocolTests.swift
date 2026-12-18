import XCTest
@testable import LidAwakeCore

final class HelperProtocolTests: XCTestCase {
    func testRequestRoundTrip() throws {
        let request = HelperRequest(id: 7, command: .setMode, mode: .auto)
        let data = try HelperProtocol.encodeRequest(request)
        let decoded = try HelperProtocol.decodeRequest(data)
        XCTAssertEqual(decoded, request)
    }

    func testUnknownFieldIsRejected() {
        let json = #"{"id":1,"command":"ping","shell":"rm -rf /"}"#
        XCTAssertThrowsError(try HelperProtocol.decodeRequest(Data(json.utf8)))
    }

    func testUnknownCommandIsRejected() {
        let json = #"{"id":1,"command":"exec"}"#
        XCTAssertThrowsError(try HelperProtocol.decodeRequest(Data(json.utf8)))
    }

    func testMalformedJSONIsRejected() {
        XCTAssertThrowsError(try HelperProtocol.decodeRequest(Data("not json".utf8)))
    }

    func testSetModeRequiresMode() {
        let json = #"{"id":1,"command":"setMode"}"#
        XCTAssertThrowsError(try HelperProtocol.decodeRequest(Data(json.utf8)))
    }

    func testSetModeRejectsTimed() {
        let json = #"{"id":1,"command":"setMode","mode":"timed"}"#
        XCTAssertThrowsError(try HelperProtocol.decodeRequest(Data(json.utf8)))
    }

    func testTimerBounds() throws {
        XCTAssertThrowsError(try HelperProtocol.decodeRequest(Data(#"{"id":1,"command":"startTimer","minutes":0}"#.utf8)))
        XCTAssertThrowsError(try HelperProtocol.decodeRequest(Data(#"{"id":1,"command":"startTimer","minutes":1441}"#.utf8)))
        let ok = try HelperProtocol.decodeRequest(Data(#"{"id":1,"command":"startTimer","minutes":1440}"#.utf8))
        XCTAssertEqual(ok.minutes, 1440)
    }

    func testThresholdBounds() throws {
        XCTAssertThrowsError(try HelperProtocol.decodeRequest(Data(#"{"id":1,"command":"setThreshold","threshold":4}"#.utf8)))
        XCTAssertThrowsError(try HelperProtocol.decodeRequest(Data(#"{"id":1,"command":"setThreshold","threshold":51}"#.utf8)))
        let low = try HelperProtocol.decodeRequest(Data(#"{"id":1,"command":"setThreshold","threshold":5}"#.utf8))
        let high = try HelperProtocol.decodeRequest(Data(#"{"id":1,"command":"setThreshold","threshold":50}"#.utf8))
        XCTAssertEqual(low.threshold, 5)
        XCTAssertEqual(high.threshold, 50)
    }

    func testResponseRoundTrip() throws {
        let status = HelperStatus(powerSource: .ac,
                                   batteryPercent: 77,
                                   isCharging: true,
                                   lidClosed: true,
                                   externalDisplayCount: 1,
                                   systemSleepDisabled: true,
                                   keepAwake: true,
                                   mode: .auto,
                                   reason: .autoOnAC,
                                   startedAt: Date(timeIntervalSince1970: 1_700_000_000),
                                   threshold: 20,
                                   timerDeadline: nil,
                                   timerMinutes: nil,
                                   lastError: nil,
                                   pendingRestore: false,
                                   helperVersion: "2.0")
        let response = HelperResponse(id: 3, ok: true, status: status)
        let data = try HelperProtocol.encodeResponse(response)
        let decoded = try HelperProtocol.decodeResponse(data)
        XCTAssertEqual(decoded.status?.startedAt, status.startedAt)
        XCTAssertEqual(decoded.status?.mode, .auto)
        XCTAssertEqual(decoded.id, 3)
    }

    func testLineFraming() {
        var buffer = Data("第一行\n第二行".utf8)
        let first = HelperProtocol.nextLine(in: &buffer)
        XCTAssertEqual(String(decoding: first ?? Data(), as: UTF8.self), "第一行")
        XCTAssertNil(HelperProtocol.nextLine(in: &buffer))
        buffer.append(Data("\n".utf8))
        let second = HelperProtocol.nextLine(in: &buffer)
        XCTAssertEqual(String(decoding: second ?? Data(), as: UTF8.self), "第二行")
        XCTAssertTrue(buffer.isEmpty)
    }
}
