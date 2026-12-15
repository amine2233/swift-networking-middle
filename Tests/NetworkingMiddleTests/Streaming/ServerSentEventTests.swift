import XCTest
@testable import NetworkingMiddle

final class ServerSentEventTests: XCTestCase {
    private func parse(_ text: String) -> [ServerSentEvent] {
        var parser = ServerSentEventParser()
        var splitter = LineSplitter()
        return splitter.append(Data(text.utf8)).compactMap { parser.parse(line: $0) }
    }

    func testSimpleEventHasDefaultType() {
        XCTAssertEqual(parse("data: hello\n\n"), [ServerSentEvent(event: "message", data: "hello")])
    }

    func testNamedEventIdAndRetry() {
        let events = parse("event: update\nid: 42\nretry: 3000\ndata: {\"a\":1}\n\n")
        XCTAssertEqual(events, [ServerSentEvent(event: "update", data: "{\"a\":1}", id: "42", retry: 3000)])
    }

    func testMultiLineDataIsJoinedWithNewline() {
        XCTAssertEqual(parse("data: a\ndata: b\ndata:\ndata: c\n\n").first?.data, "a\nb\n\nc")
    }

    func testCommentsAreIgnored() {
        XCTAssertEqual(parse(": keep-alive\ndata: x\n: another\n\n").map(\.data), ["x"])
    }

    func testOnlyOneLeadingSpaceIsRemoved() {
        XCTAssertEqual(parse("data:   three\n\n").first?.data, "  three")
        XCTAssertEqual(parse("data:nospace\n\n").first?.data, "nospace")
    }

    func testFieldWithoutColonHasEmptyValue() {
        XCTAssertEqual(parse("data\n\n").map(\.data), [""])
    }

    func testBlankLineWithoutDataDoesNotDispatch() {
        XCTAssertEqual(parse("event: ping\n\nid: 1\n\n"), [])
    }

    func testEventTypeIsResetBetweenEvents() {
        XCTAssertEqual(parse("event: a\ndata: 1\n\ndata: 2\n\n").map(\.event), ["a", "message"])
    }

    func testLastEventIDPersistsAcrossEventsAndIsExposed() {
        var parser = ServerSentEventParser()
        let lines = ["id: 7", "data: a", "", "data: b", ""]
        let events = lines.compactMap { parser.parse(line: $0) }
        XCTAssertEqual(events.map(\.id), ["7", "7"])
        XCTAssertEqual(parser.lastEventID, "7")
    }

    func testInvalidRetryIsIgnoredAndIDWithNulIsIgnored() {
        var parser = ServerSentEventParser()
        _ = parser.parse(line: "retry: abc")
        _ = parser.parse(line: "id: a\0b")
        XCTAssertNil(parser.reconnectionTime)
        XCTAssertNil(parser.lastEventID)
        _ = parser.parse(line: "retry: 1500")
        XCTAssertEqual(parser.reconnectionTime, 1500)
    }

    func testUnknownFieldsAreIgnoredAndBOMIsStripped() {
        XCTAssertEqual(parse("\u{FEFF}foo: bar\ndata: ok\n\n").map(\.data), ["ok"])
    }

    func testIncompleteEventAtEndOfStreamIsDiscarded() async throws {
        let events = try await collect(makeBody("data: done\n\ndata: trunca").serverSentEvents())
        XCTAssertEqual(events.map(\.data), ["done"])
    }

    func testSequenceWithArbitraryChunkBoundariesAndCRLF() async throws {
        let text = "event: a\r\ndata: 1\r\n\r\n: ping\r\n\r\nid: 9\r\ndata: 2\r\ndata: 3\r\n\r\n"
        // One byte per chunk: the worst case for chunk boundaries.
        let chunks = text.utf8.map { Data([$0]) }
        let events = try await collect(makeBody(chunks).serverSentEvents())
        XCTAssertEqual(events, [
            ServerSentEvent(event: "a", data: "1"),
            ServerSentEvent(event: "message", data: "2\n3", id: "9")
        ])
    }
}
