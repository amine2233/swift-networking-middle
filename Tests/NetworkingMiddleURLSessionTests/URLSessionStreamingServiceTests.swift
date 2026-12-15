import NetworkingMiddle
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import NetworkingMiddleURLSession

final class URLSessionStreamingServiceTests: XCTestCase {
    private var server: LocalStreamingServer!
    private var baseURL: String!

    override func setUpWithError() throws {
        try super.setUpWithError()
        server = try LocalStreamingServer()
        baseURL = "http://127.0.0.1:\(server.port)"
    }

    override func tearDown() {
        server.stop()
        server = nil
        super.tearDown()
    }

    private func makeService() -> URLSessionStreamingService {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.connectionProxyDictionary = [:]
        return URLSessionStreamingService(configuration: configuration)
    }

    private func makeProvider() -> StreamingNetworkProvider {
        NetworkProviderFactory.createStreaming(
            networkService: URLSession.shared,
            streamingService: makeService(),
            modifiers: [RequestModifierFactory.header(forHttpHeaderKey: "X-Test", value: "1")]
        )
    }

    private func get(_ path: String) -> Request {
        RequestFactory.create(path: path, method: .get)
    }

    func testDeliversHeadThenBodyChunks() async throws {
        let first = "{\"n\":1}\n"
        let second = "{\"n\":2}\n{\"n"
        let third = "\":3}\n"
        server.register(
            .init(
                headers: ["Content-Type": "application/x-ndjson"],
                chunks: [Data(first.utf8), Data(second.utf8), Data(third.utf8)],
                chunkInterval: 0.02
            ),
            path: "/ndjson"
        )

        struct Item: Decodable, Sendable { let n: Int }
        let response = try await makeProvider().stream(baseURL: baseURL, request: get("/ndjson"))

        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(response.value(forHTTPHeaderField: "content-type"), "application/x-ndjson")
        let items = try await collect(response.jsonLines(of: Item.self))
        XCTAssertEqual(items.map(\.n), [1, 2, 3])
    }

    func testParsesServerSentEvents() async throws {
        server.register(
            .init(
                headers: ["Content-Type": "text/event-stream"],
                chunks: [Data("event: tick\ndata: 1\n\n: ka\n\nda".utf8), Data("ta: 2\n\n".utf8)]
            ),
            path: "/sse"
        )

        let response = try await makeProvider().stream(baseURL: baseURL, request: get("/sse"))
        let events = try await collect(response.serverSentEvents())

        XCTAssertEqual(events.map(\.event), ["tick", "message"])
        XCTAssertEqual(events.map(\.data), ["1", "2"])
    }

    func testRejectedStatusThrowsWithErrorBodyAndNeverStreamsIt() async throws {
        server.register(
            .init(statusCode: 404, chunks: [Data("not here".utf8)]),
            path: "/missing"
        )
        do {
            _ = try await makeProvider().stream(baseURL: baseURL, request: get("/missing"))
            XCTFail("Expected an error")
        } catch let NetworkStreamError.unacceptableStatusCode(statusCode, body) {
            XCTAssertEqual(statusCode, 404)
            XCTAssertEqual(String(data: body, encoding: .utf8), "not here")
        } catch {
            XCTFail("Unexpected error \(error)")
        }
    }

    func testFailureBeforeHeadIsThrown() async throws {
        server.register(.init(failBeforeHead: true), path: "/offline")
        do {
            _ = try await makeProvider().stream(baseURL: baseURL, request: get("/offline"))
            XCTFail("Expected an error")
        } catch {
            XCTAssertNotNil(error as? URLError, "Expected a URLError, got \(error)")
        }
    }

    func testFailureAfterHeadTerminatesTheBodyWithTheErrorAfterTheChunks() async throws {
        server.register(
            .init(chunks: [Data("a\nb\n".utf8)], failAfterChunks: true),
            path: "/drop"
        )
        let response = try await makeProvider().stream(baseURL: baseURL, request: get("/drop"))

        var lines: [String] = []
        do {
            for try await line in response.lines() { lines.append(line) }
            XCTFail("Expected an error")
        } catch {
            XCTAssertNotNil(error as? URLError, "Expected a URLError, got \(error)")
        }
        XCTAssertEqual(lines, ["a", "b"])
    }

    func testModifiersReachTheTransport() async throws {
        server.register(.init(chunks: [Data("ok".utf8)]), path: "/headers")
        let response = try await makeProvider().stream(baseURL: baseURL, request: get("/headers"))
        XCTAssertEqual(response.request.value(forHTTPHeaderField: "X-Test"), "1")
    }

    func testCancellingTheConsumerStopsTheNetworkTask() async throws {
        server.register(
            .init(chunks: [Data("tick\n".utf8)], hold: true),
            path: "/endless"
        )
        let provider = makeProvider()
        let baseURL = baseURL!
        let request = get("/endless")
        let firstLine = expectation(description: "first line")

        let task = Task {
            let response = try await provider.stream(baseURL: baseURL, request: request)
            for try await _ in response.lines() { firstLine.fulfill() }
        }

        await fulfillment(of: [firstLine], timeout: 5)
        XCTAssertFalse(server.didDisconnect(path: "/endless"))
        task.cancel()
        _ = try? await task.value

        try await waitUntil { server.didDisconnect(path: "/endless") }
        XCTAssertTrue(server.didDisconnect(path: "/endless"), "the connection must be closed")
    }

    func testCancellingBeforeTheHeadCancelsTheNetworkTask() async throws {
        server.register(.init(headDelay: 30), path: "/slow-head")
        let provider = makeProvider()
        let baseURL = baseURL!
        let request = get("/slow-head")

        let task = Task { try await provider.stream(baseURL: baseURL, request: request) }
        try await Task.sleep(nanoseconds: 200_000_000)
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError, "got \(error)")
        }
        try await waitUntil { server.didDisconnect(path: "/slow-head") }
        XCTAssertTrue(server.didDisconnect(path: "/slow-head"))
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func collect<S: AsyncSequence>(_ sequence: S) async throws -> [S.Element] {
        var result: [S.Element] = []
        for try await element in sequence { result.append(element) }
        return result
    }
}
