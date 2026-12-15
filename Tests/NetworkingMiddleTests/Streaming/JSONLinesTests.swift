import XCTest
@testable import NetworkingMiddle

final class JSONLinesTests: XCTestCase {
    struct Item: Decodable, Sendable, Equatable {
        let id: Int
        let name: String
    }

    func testDecodesOneValuePerLine() async throws {
        let body = makeBody("{\"id\":1,\"name\":\"a\"}\n{\"id\":2,", "\"name\":\"b\"}\n")
        let items = try await collect(body.jsonLines(of: Item.self))
        XCTAssertEqual(items, [Item(id: 1, name: "a"), Item(id: 2, name: "b")])
    }

    func testSkipsBlankLinesAndHandlesLastLineWithoutNewline() async throws {
        let body = makeBody("{\"id\":1,\"name\":\"a\"}\r\n\r\n  \n{\"id\":2,\"name\":\"b\"}")
        let items: [Item] = try await collect(body.jsonLines())
        XCTAssertEqual(items.map(\.id), [1, 2])
    }

    func testInvalidLineThrowsDecodingErrorAfterValidOnes() async {
        let body = makeBody("{\"id\":1,\"name\":\"a\"}\nnot json\n{\"id\":3,\"name\":\"c\"}\n")
        var received: [Item] = []
        do {
            for try await item in body.jsonLines(of: Item.self) { received.append(item) }
            XCTFail("Expected a decoding error")
        } catch {
            XCTAssertTrue(error is DecodingError)
        }
        XCTAssertEqual(received.map(\.id), [1])
    }

    func testCustomDecoderIsUsed() async throws {
        struct Snake: Decodable, Sendable { let firstName: String }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let items = try await collect(makeBody("{\"first_name\":\"x\"}\n").jsonLines(of: Snake.self, decoder: decoder))
        XCTAssertEqual(items.map(\.firstName), ["x"])
    }
}
