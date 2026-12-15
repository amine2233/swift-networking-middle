import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import NetworkingMiddle
@testable import NetworkingMiddleConnectionMock

final class MockNetworkServiceTests: XCTestCase {
    private var service: MockNetworkService!

    override func setUp() {
        super.setUp()
        service = MockNetworkService()
    }

    override func tearDown() {
        service.reset()
        service = nil
        super.tearDown()
    }

    // MARK: - Stubs

    func testProviderDecodesStubbedJSON() async throws {
        struct User: Decodable, Equatable {
            let id: Int
            let name: String
        }

        service.stub(
            .get("/users/1").withQuery(["page": "2"]),
            .json(#"{"id":1,"name":"Amine"}"#)
        )

        let provider = NetworkProviderFactory.create(networkService: service)
        let response = try await provider.request(
            baseURL: "https://api.example.com",
            request: RequestFactory.create(
                path: "/users/1",
                method: .get,
                parameters: RequestParametersFactory.queryParameters(query: ["page": "2"])
            )
        )

        try response.validate()
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(try response.decode(User.self, using: JSONDecoder()), User(id: 1, name: "Amine"))
        XCTAssertEqual(service.requestCount, 1)
        XCTAssertEqual(service.recordedRequests.first?.url?.absoluteString, "https://api.example.com/users/1?page=2")
    }

    func testQueryMismatchDoesNotMatch() async throws {
        service.stub(.get("/users").withQuery(["page": "2"]), .json("[]"))

        let provider = NetworkProviderFactory.create(networkService: service)
        let response = try await provider.request(
            baseURL: "https://api.example.com",
            request: RequestFactory.create(path: "/users", method: .get)
        )

        XCTAssertThrowsError(try response.validate()) { error in
            guard case let MockNetworkServiceError.noStubMatched(method, url) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(method, "GET")
            XCTAssertEqual(url, "https://api.example.com/users")
        }
    }

    func testMostRecentStubWins() async throws {
        service.stub(.get("/value"), .text("first"))
        service.stub(.get("/value"), .text("second"))

        let provider = NetworkProviderFactory.create(networkService: service)
        let response = try await provider.request(
            baseURL: "https://api.example.com",
            request: RequestFactory.create(path: "/value", method: .get)
        )

        XCTAssertEqual(response.body.flatMap { String(data: $0, encoding: .utf8) }, "second")
    }

    func testSequentialResponsesRepeatTheLastOne() async throws {
        service.stub(
            .get("/retry"),
            .empty(statusCode: 503),
            .json(#"{"ok":true}"#)
        )

        let provider = NetworkProviderFactory.create(networkService: service)

        for expectedStatus in [503, 200, 200] {
            let response = try await provider.request(
                baseURL: "https://api.example.com",
                request: RequestFactory.create(path: "/retry", method: .get)
            )
            XCTAssertEqual(response.statusCode, expectedStatus)
        }
    }

    func testHandlerReceivesTheRequestAndCanThrow() async throws {
        service.stub(.post("/echo")) { request in
            let body = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            if body == "fail" {
                throw MockHandlerError.boom
            }
            return .text("echo:\(body)", statusCode: 201)
        }

        let provider = NetworkProviderFactory.create(networkService: service)

        let ok = try await provider.request(
            baseURL: "https://api.example.com",
            request: RequestFactory.create(
                path: "/echo",
                method: .post,
                body: RequestBodyFactory.stringBody("hello")
            )
        )
        try ok.validate()
        XCTAssertEqual(ok.statusCode, 201)
        XCTAssertEqual(ok.body.flatMap { String(data: $0, encoding: .utf8) }, "echo:hello")

        let failed = try await provider.request(
            baseURL: "https://api.example.com",
            request: RequestFactory.create(
                path: "/echo",
                method: .post,
                body: RequestBodyFactory.stringBody("fail")
            )
        )
        XCTAssertThrowsError(try failed.validate()) { error in
            XCTAssertTrue(error is MockHandlerError)
        }
    }

    func testFailureResponseDeliversTransportError() async throws {
        service.stub(.get("/down"), .failure(URLError(.cannotConnectToHost)))

        let provider = NetworkProviderFactory.create(networkService: service)
        let response = try await provider.request(
            baseURL: "https://api.example.com",
            request: RequestFactory.create(path: "/down", method: .get)
        )

        XCTAssertThrowsError(try response.validate()) { error in
            XCTAssertEqual((error as? URLError)?.code, .cannotConnectToHost)
        }
    }

    func testHeadersAreCaseInsensitiveAndContentTypeIsSet() async throws {
        service.stub(
            .get("/auth").withHeader("Authorization", value: "Bearer token"),
            .json(#"{"ok":true}"#)
        )

        let provider = NetworkProviderFactory.create(
            networkService: service,
            modifiers: [RequestModifierFactory.bearerToken(token: "token")]
        )
        let response = try await provider.request(
            baseURL: "https://api.example.com",
            request: RequestFactory.create(path: "/auth", method: .get)
        )

        try response.validate()
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(service.recordedRequests.first?.value(forHTTPHeaderField: "authorization"), "Bearer token")
    }

    func testPrefixPathAndPredicateMatchers() async throws {
        service.stub(.method(.get, path: "/users/*"), .text("user"))
        service.stub(
            MockRequestMatcher { $0.value(forHTTPHeaderField: "X-Debug") == "1" },
            .text("debug")
        )

        let provider = NetworkProviderFactory.create(networkService: service)

        let user = try await provider.request(
            baseURL: "https://api.example.com",
            request: RequestFactory.create(path: "/users/42/posts", method: .get)
        )
        XCTAssertEqual(user.body.flatMap { String(data: $0, encoding: .utf8) }, "user")

        let debug = try await provider.request(
            baseURL: "https://api.example.com",
            request: RequestFactory.create(
                path: "/health",
                method: .get,
                headers: ["X-Debug": "1"]
            )
        )
        XCTAssertEqual(debug.body.flatMap { String(data: $0, encoding: .utf8) }, "debug")
    }

    func testRecordedRequestsCanBeFilteredAndReset() async throws {
        service.stub(.any(), .empty(statusCode: 200))

        let provider = NetworkProviderFactory.create(networkService: service)
        _ = try await provider.request(
            baseURL: "https://api.example.com",
            request: RequestFactory.create(path: "/a", method: .get)
        )
        _ = try await provider.request(
            baseURL: "https://api.example.com",
            request: RequestFactory.create(path: "/b", method: .post)
        )

        XCTAssertEqual(service.requestCount, 2)
        XCTAssertEqual(service.recordedRequests(matching: .post("/b")).count, 1)

        service.reset()
        XCTAssertEqual(service.requestCount, 0)
        XCTAssertEqual(service.stubCount, 0)
    }

    func testWaitForRequests() async throws {
        service.stub(.any(), .empty(statusCode: 200))

        let mock = service!
        let task = Task {
            let provider = NetworkProviderFactory.create(networkService: mock)
            _ = try? await provider.request(
                baseURL: "https://api.example.com",
                request: RequestFactory.create(path: "/slow", method: .get)
            )
        }

        let seen = await service.waitForRequests(1, timeout: 1)
        task.cancel()

        XCTAssertTrue(seen)
        XCTAssertEqual(service.stubCount, 1)
    }

    // MARK: - Task lifecycle

    func testTaskDoesNotCompleteBeforeResume() async throws {
        service.stub(.get("/data"), .text("payload"))

        let inverted = expectation(description: "not called before resume")
        inverted.isInverted = true
        let called = expectation(description: "called after resume")
        let result = Box<(Data?, URLResponse?, Error?)?>()
        let invertedSignal = Signal(inverted)
        let calledSignal = Signal(called)

        let task = service.dataTask(request: URLRequest(url: URL(string: "https://api.example.com/data")!)) {
            result.set(($0, $1, $2))
            if $0 == nil {
                invertedSignal.fulfill()
            }
            calledSignal.fulfill()
        }

        await fulfillment(of: [inverted], timeout: 0.1)
        XCTAssertNil(result.get)

        task.resume()
        await fulfillment(of: [called], timeout: 1)

        let completion = result.get ?? nil
        XCTAssertEqual(completion?.0.flatMap { String(data: $0, encoding: .utf8) }, "payload")
        XCTAssertEqual((completion?.1 as? HTTPURLResponse)?.statusCode, 200)
    }

    func testCancellingDeliversCancelledError() async throws {
        service.stub(.get("/slow"), .text("too late", delay: 5))

        let called = expectation(description: "cancelled completion")
        let result = Box<(Error?)>()
        let calledSignal = Signal(called)

        let task = service.dataTask(request: URLRequest(url: URL(string: "https://api.example.com/slow")!)) { _, _, error in
            result.set(error)
            calledSignal.fulfill()
        }
        task.resume()
        task.cancel()

        await fulfillment(of: [called], timeout: 1)

        XCTAssertEqual(((result.get ?? nil) as? URLError)?.code, .cancelled)
    }

    func testDelayIsHonored() async throws {
        service.stub(.get("/delayed"), .text("later", delay: 0.2))

        let started = Date()
        let provider = NetworkProviderFactory.create(networkService: service)
        let response = try await provider.request(
            baseURL: "https://api.example.com",
            request: RequestFactory.create(path: "/delayed", method: .get)
        )

        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.15)
        XCTAssertEqual(response.body.flatMap { String(data: $0, encoding: .utf8) }, "later")
    }

    func testURLBasedDataTask() async throws {
        service.stub(.get("/url"), .text("ok", statusCode: 202))

        let called = expectation(description: "completion")
        let status = Box<Int?>()
        let calledSignal = Signal(called)

        let task = service.dataTask(url: URL(string: "https://api.example.com/url")!) { _, response, _ in
            status.set((response as? HTTPURLResponse)?.statusCode)
            calledSignal.fulfill()
        }
        task.resume()

        await fulfillment(of: [called], timeout: 1)
        XCTAssertEqual(status.get, 202)
    }
}

private enum MockHandlerError: Error {
    case boom
}

private final class Signal: @unchecked Sendable {
    private let expectation: XCTestExpectation

    init(_ expectation: XCTestExpectation) {
        self.expectation = expectation
    }

    func fulfill() {
        expectation.fulfill()
    }
}

private final class Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value?

    func set(_ value: Value) {
        lock.lock()
        self.value = value
        lock.unlock()
    }

    var get: Value? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
