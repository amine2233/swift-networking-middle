import XCTest
@testable import NetworkingMiddle

final class LineSequenceTests: XCTestCase {
    func testSplitterHandlesAllTerminators() {
        var splitter = LineSplitter()
        let lines = splitter.append(Data("a\nb\r\nc\rd\n".utf8))
        XCTAssertEqual(lines, ["a", "b", "c", "d"])
        XCTAssertNil(splitter.finish())
    }

    func testSplitterKeepsEmptyLines() {
        var splitter = LineSplitter()
        XCTAssertEqual(splitter.append(Data("a\n\nb\n".utf8)), ["a", "", "b"])
    }

    func testSplitterHandlesCRLFSplitAcrossChunks() {
        var splitter = LineSplitter()
        XCTAssertEqual(splitter.append(Data("a\r".utf8)), ["a"])
        XCTAssertEqual(splitter.append(Data("\nb\r\n".utf8)), ["b"])
        XCTAssertNil(splitter.finish())
    }

    func testSplitterHandlesLineSplitAcrossChunksAndFlushesUnterminatedLine() {
        var splitter = LineSplitter()
        XCTAssertEqual(splitter.append(Data("hel".utf8)), [])
        XCTAssertEqual(splitter.append(Data("lo\nwor".utf8)), ["hello"])
        XCTAssertEqual(splitter.finish(), "wor")
        XCTAssertNil(splitter.finish())
    }

    func testSplitterDoesNotCorruptMultiByteCharactersSplitAcrossChunks() {
        let bytes = Array("café ☕\n".utf8)
        var splitter = LineSplitter()
        // Split in the middle of the 3-byte "☕" character.
        let cut = bytes.count - 3
        XCTAssertEqual(splitter.append(Data(bytes[..<cut])), [])
        XCTAssertEqual(splitter.append(Data(bytes[cut...])), ["café ☕"])
    }

    func testLinesSequence() async throws {
        let lines = try await collect(makeBody("one\ntw", "o\n\nthree").lines())
        XCTAssertEqual(lines, ["one", "two", "", "three"])
    }

    func testLinesSequenceOmittingEmptyLines() async throws {
        let lines = try await collect(makeBody("one\n\n\ntwo\n").lines(omittingEmptyLines: true))
        XCTAssertEqual(lines, ["one", "two"])
    }

    func testLinesSequencePropagatesUpstreamError() async {
        struct Boom: Error {}
        var received: [String] = []
        do {
            for try await line in makeBody([Data("a\nb".utf8)], failingWith: Boom()).lines() {
                received.append(line)
            }
            XCTFail("Expected an error")
        } catch {
            XCTAssertTrue(error is Boom)
        }
        XCTAssertEqual(received, ["a"])
    }
}
