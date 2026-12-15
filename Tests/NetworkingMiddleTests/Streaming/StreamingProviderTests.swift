import NetworkingMiddleTesting
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import NetworkingMiddle

final class StreamingProviderTests: XCTestCase {
    private let baseURL = "https://example.com"
    private var request: Request { RequestFactory.create(path: "/events", method: .get) }

    private func makeProvider(
        _ service: NetworkStreamingService,
        modifiers: [RequestModifier] = [],
        streamInterceptors: [StreamInterceptor] = [],
        configuration: NetworkClientConfiguration = .init()
    ) -> StreamingNetworkProvider {
        NetworkProviderFactory.createStreaming(
            networkService: URLSession.shared,
            streamingService: service,
            modifiers: modifiers,
            streamInterceptors: streamInterceptors,
            configuration: configuration
        )
    }

    func testStreamsChunksAndExposesHead() async throws {
        let service = NetworkStreamingServiceMock(
            statusCode: 200,
            headers: ["Content-Type": "text/event-stream"],
            script: [.chunk("data: a\n\n"), .chunk("data: b\n\n")]
        )
        let response = try await makeProvider(service).stream(baseURL: baseURL, request: request)

        XCTAssertEqual(response.statusCode, 200)
        XCTAssertTrue(response.isSuccessful)
        XCTAssertEqual(response.value(forHTTPHeaderField: "content-type"), "text/event-stream")
        let events = try await collect(response.serverSentEvents())
        XCTAssertEqual(events.map(\.data), ["a", "b"])
        XCTAssertEqual(service.requests.first?.url?.absoluteString, "https://example.com/events")
    }

    func testStreamResponseCanBeBuiltFromPlainHeaders() async throws {
        let response = StreamResponse(
            request: URLRequest(url: URL(string: "https://example.com")!),
            statusCode: 201,
            headers: ["X-Request-Id": "abc"],
            body: makeBody("x")
        )
        XCTAssertEqual(response.value(forHTTPHeaderField: "x-request-id"), "abc")
        XCTAssertNil(response.value(forHTTPHeaderField: "missing"))
    }

    func testRequestModifiersApplyToStreamedRequests() async throws {
        let service = NetworkStreamingServiceMock(script: [.chunk("x")])
        let provider = makeProvider(service, modifiers: [
            RequestModifierFactory.bearerToken(token: "secret"),
            RequestModifierFactory.header(forHttpHeaderKey: "Accept", value: "text/event-stream")
        ]).modifyRequests { _, request in
            request = request.set("1", forHttpHeaderKey: "X-From-Chain")
        }

        _ = try await provider.stream(baseURL: baseURL, request: request)

        let sent = try XCTUnwrap(service.requests.first)
        XCTAssertEqual(sent.value(forHTTPHeaderField: "Authorization"), "Bearer secret")
        XCTAssertEqual(sent.value(forHTTPHeaderField: "Accept"), "text/event-stream")
        XCTAssertEqual(sent.value(forHTTPHeaderField: "X-From-Chain"), "1")
    }

    func testChainingKeepsStreamingCapabilityWithoutCast() async throws {
        let service = NetworkStreamingServiceMock(script: [.chunk("x")])
        // Each call returns `StreamingNetworkProvider`, `stream` is reachable at the end of the chain.
        let provider = makeProvider(service)
            .modifyRequests { _, _ in }
            .intercept { baseURL, request, next in try await next(baseURL, request) }
            .interceptStream { baseURL, request, next in try await next(baseURL, request) }

        let response = try await provider.stream(baseURL: baseURL, request: request)
        XCTAssertEqual(response.statusCode, 200)
    }

    func testStreamInterceptorsAreNestedInTheSameOrderAsInterceptors() async throws {
        let log = Log()
        let service = NetworkStreamingServiceMock(script: [.chunk("x")])
        let provider = makeProvider(service)
            .interceptStream { baseURL, request, next in
                await log.add("first:before")
                let response = try await next(baseURL, request)
                await log.add("first:after:\(response.statusCode)")
                return response
            }
            .interceptStream { baseURL, request, next in
                await log.add("second:before")
                let response = try await next(baseURL, request)
                await log.add("second:after")
                return response
            }

        _ = try await provider.stream(baseURL: baseURL, request: request)

        // Same convention as `Interceptor`: the first added is the outermost, the last added is the
        // closest to the transport.
        let entries = await log.entries
        XCTAssertEqual(entries, ["first:before", "second:before", "second:after", "first:after:200"])
    }

    func testStreamInterceptorCanObserveChunksByReplacingBody() async throws {
        let counter = Log()
        let service = NetworkStreamingServiceMock(script: [.chunk("a"), .chunk("b")])
        let provider = makeProvider(service).interceptStream { baseURL, request, next in
            let response = try await next(baseURL, request)
            let observed = AsyncThrowingStream<Data, Error> { continuation in
                let task = Task {
                    do {
                        for try await chunk in response.body {
                            await counter.add("chunk")
                            continuation.yield(chunk)
                        }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
            return response.replacingBody(with: observed)
        }

        let response = try await provider.stream(baseURL: baseURL, request: request)
        let chunks = try await collect(response.body)

        XCTAssertEqual(chunks.count, 2)
        let entries = await counter.entries
        XCTAssertEqual(entries, ["chunk", "chunk"])
    }

    func testStatusIsValidatedBeforeTheBodyIsStreamed() async {
        let service = NetworkStreamingServiceMock(
            statusCode: 401,
            script: [.chunk("{\"error\":\"unauthorized\"}")]
        )
        do {
            _ = try await makeProvider(service).stream(baseURL: baseURL, request: request)
            XCTFail("Expected an error")
        } catch let NetworkStreamError.unacceptableStatusCode(statusCode, body) {
            XCTAssertEqual(statusCode, 401)
            XCTAssertEqual(String(data: body, encoding: .utf8), "{\"error\":\"unauthorized\"}")
        } catch {
            XCTFail("Unexpected error \(error)")
        }
    }

    func testErrorBodyIsTruncatedToTheConfiguredLimit() async {
        let service = NetworkStreamingServiceMock(statusCode: 500, script: [.chunk("0123456789"), .chunk("abcdef")])
        let configuration = NetworkClientConfiguration(streaming: .init(errorBodyLimit: 12))
        do {
            _ = try await makeProvider(service, configuration: configuration)
                .stream(baseURL: baseURL, request: request)
            XCTFail("Expected an error")
        } catch let NetworkStreamError.unacceptableStatusCode(_, body) {
            XCTAssertEqual(String(data: body, encoding: .utf8), "0123456789ab")
        } catch {
            XCTFail("Unexpected error \(error)")
        }
    }

    func testAcceptableStatusCodesAreConfigurable() async throws {
        let service = NetworkStreamingServiceMock(statusCode: 206, script: [.chunk("x")])
        let configuration = NetworkClientConfiguration(streaming: .init(acceptableStatusCodes: 200 ..< 300))
        let response = try await makeProvider(service, configuration: configuration)
            .stream(baseURL: baseURL, request: request)
        XCTAssertEqual(response.statusCode, 206)

        let strict = NetworkClientConfiguration(streaming: .init(acceptableStatusCodes: 200 ..< 201))
        do {
            _ = try await makeProvider(service, configuration: strict).stream(baseURL: baseURL, request: request)
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? NetworkStreamError, .unacceptableStatusCode(206, body: Data("x".utf8)))
        }
    }

    func testStatusErrorIsSeenByStreamInterceptors() async {
        let log = Log()
        let service = NetworkStreamingServiceMock(statusCode: 503)
        let provider = makeProvider(service).interceptStream { baseURL, request, next in
            do {
                return try await next(baseURL, request)
            } catch {
                await log.add("intercepted:\(error)")
                throw error
            }
        }
        _ = try? await provider.stream(baseURL: baseURL, request: request)
        let entries = await log.entries
        XCTAssertEqual(entries.count, 1)
    }

    func testOpenErrorIsThrown() async {
        struct Offline: Error {}
        let service = NetworkStreamingServiceMock(openError: Offline())
        do {
            _ = try await makeProvider(service).stream(baseURL: baseURL, request: request)
            XCTFail("Expected an error")
        } catch {
            XCTAssertTrue(error is Offline)
        }
    }

    func testBodyErrorTerminatesTheStreamAfterReceivedChunks() async {
        struct Dropped: Error {}
        let service = NetworkStreamingServiceMock(script: [.chunk("a\n"), .fail(Dropped())])
        let response = try? await makeProvider(service).stream(baseURL: baseURL, request: request)
        var lines: [String] = []
        do {
            for try await line in try XCTUnwrap(response).lines() { lines.append(line) }
            XCTFail("Expected an error")
        } catch {
            XCTAssertTrue(error is Dropped)
        }
        XCTAssertEqual(lines, ["a"])
    }

    func testProviderWithoutStreamingServiceThrows() async {
        let provider = NetworkProviderFactory.create(networkService: URLSession.shared)
        do {
            _ = try await (provider as? StreamingNetworkProvider)?.stream(baseURL: baseURL, request: request)
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? NetworkStreamError, .streamingNotConfigured)
        }
    }

    func testRegularProviderStaysUnaffected() async throws {
        // The non-streaming factory still returns a provider usable as before.
        let provider = NetworkProviderFactory.create(networkService: URLSession.shared)
        XCTAssertNotNil(provider.newBuilder(path: "/x", method: .get, parameters: nil, body: nil, headers: [:]))
    }

    // MARK: Cancellation

    func testCancellingTheConsumerCancelsTheUnderlyingStream() async throws {
        let service = NetworkStreamingServiceMock(script: [.chunk("tick\n"), .hold])
        let provider = makeProvider(service)
        let received = expectation(description: "first line received")
        let (baseURL, request) = (baseURL, request)

        let task = Task {
            let response = try await provider.stream(baseURL: baseURL, request: request)
            for try await _ in response.lines() { received.fulfill() }
        }

        await fulfillment(of: [received], timeout: 5)
        task.cancel()
        _ = try? await task.value

        try await waitUntil { service.cancelledCount == 1 }
        XCTAssertEqual(service.cancelledCount, 1)
    }

    func testCancellingBeforeTheHeadThrowsCancellation() async {
        let service = NetworkStreamingServiceMock(script: [.chunk("x")])
        let provider = makeProvider(service)
        let (baseURL, request) = (baseURL, request)
        let task = Task {
            try await Task.sleep(nanoseconds: 50_000_000)
            return try await provider.stream(baseURL: baseURL, request: request)
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }
}

private actor Log {
    private(set) var entries: [String] = []
    func add(_ entry: String) { entries.append(entry) }
}
