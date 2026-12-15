import NetworkingMiddle
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import NetworkingMiddleURLSession

final class URLSessionStreamingServiceTests: XCTestCase {
    private let baseURL = "https://stream.test"

    private func makeService() -> URLSessionStreamingService {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StreamingStubProtocol.self]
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
        StreamingStubProtocol.register(
            .init(
                headers: ["Content-Type": "application/x-ndjson"],
                chunks: [Data("{\"n\":1}\n".utf8), Data("{\"n\":2}\n{\"n".utf8), Data("\":3}\n".utf8)],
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
        StreamingStubProtocol.register(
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

    func testRejectedStatusThrowsWithErrorBodyAndNeverStreamsIt() async {
        StreamingStubProtocol.register(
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

    func testFailureBeforeHeadIsThrown() async {
        StreamingStubProtocol.register(.init(failBeforeHead: .notConnectedToInternet), path: "/offline")
        do {
            _ = try await makeProvider().stream(baseURL: baseURL, request: get("/offline"))
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet)
        }
    }

    func testFailureAfterHeadTerminatesTheBodyWithTheErrorAfterTheChunks() async throws {
        StreamingStubProtocol.register(
            .init(chunks: [Data("a\nb\n".utf8)], failAfterChunks: .networkConnectionLost),
            path: "/drop"
        )
        let response = try await makeProvider().stream(baseURL: baseURL, request: get("/drop"))

        var lines: [String] = []
        do {
            for try await line in response.lines() { lines.append(line) }
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .networkConnectionLost)
        }
        XCTAssertEqual(lines, ["a", "b"])
    }

    func testModifiersReachTheTransport() async throws {
        StreamingStubProtocol.register(.init(chunks: [Data("ok".utf8)]), path: "/headers")
        let response = try await makeProvider().stream(baseURL: baseURL, request: get("/headers"))
        XCTAssertEqual(response.request.value(forHTTPHeaderField: "X-Test"), "1")
    }

    func testCancellingTheConsumerStopsTheNetworkTask() async throws {
        StreamingStubProtocol.register(
            .init(chunks: [Data("tick\n".utf8)], hold: true),
            path: "/endless"
        )
        let provider = makeProvider()
        let baseURL = baseURL
        let request = get("/endless")
        let firstLine = expectation(description: "first line")

        let task = Task {
            let response = try await provider.stream(baseURL: baseURL, request: request)
            for try await _ in response.lines() { firstLine.fulfill() }
        }

        await fulfillment(of: [firstLine], timeout: 5)
        XCTAssertFalse(StreamingStubProtocol.didStopLoading(path: "/endless"))
        task.cancel()
        _ = try? await task.value

        try await waitUntil { StreamingStubProtocol.didStopLoading(path: "/endless") }
        XCTAssertTrue(StreamingStubProtocol.didStopLoading(path: "/endless"), "the URLSession task must be cancelled")
    }

    func testCancellingBeforeTheHeadCancelsTheNetworkTask() async throws {
        StreamingStubProtocol.register(.init(headDelay: 30), path: "/slow-head")
        let provider = makeProvider()
        let baseURL = baseURL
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
        try await waitUntil { StreamingStubProtocol.didStopLoading(path: "/slow-head") }
        XCTAssertTrue(StreamingStubProtocol.didStopLoading(path: "/slow-head"))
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
