import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import NetworkingMiddle
@testable import NetworkingMiddleConnectionMock

final class MockConnectionConditionTests: XCTestCase {
    private let baseURL = "https://api.example.com"
    private var service: MockNetworkService!
    private var provider: NetworkProvider!

    override func setUp() {
        super.setUp()
        service = MockNetworkService()
        service.stub(.get("/ping"), .json(#"{"ok":true}"#))
        provider = NetworkProviderFactory.create(networkService: service)
    }

    override func tearDown() {
        provider = nil
        service.reset()
        service = nil
        super.tearDown()
    }

    // MARK: - Helpers

    private func get(_ path: String = "/ping") async throws -> Response {
        try await fetch(provider, path)
    }

    private func failureCode(_ path: String = "/ping") async -> URLError.Code? {
        await transportErrorCode(provider, path)
    }

    // MARK: - Online

    func testDefaultConditionIsOnline() async throws {
        XCTAssertEqual(service.condition, .online)
        let response = try await get()
        XCTAssertEqual(response.statusCode, 200)
    }

    // MARK: - Failing conditions

    func testOfflineFailsWithNotConnectedToInternet() async {
        service.condition = .offline
        let code = await failureCode()
        XCTAssertEqual(code, .notConnectedToInternet)
    }

    func testTimeoutFailsWithTimedOut() async {
        service.condition = .timeout
        let code = await failureCode()
        XCTAssertEqual(code, .timedOut)
    }

    func testConnectionLostFailsWithNetworkConnectionLost() async {
        service.condition = .connectionLost
        let code = await failureCode()
        XCTAssertEqual(code, .networkConnectionLost)
    }

    func testDNSFailureFailsWithCannotFindHost() async {
        service.condition = .dnsFailure
        let code = await failureCode()
        XCTAssertEqual(code, .cannotFindHost)
    }

    func testFailingConditionsKeepFailingUntilChanged() async {
        service.condition = .offline
        for _ in 0..<3 {
            let code = await failureCode()
            XCTAssertEqual(code, .notConnectedToInternet)
        }
        XCTAssertEqual(service.condition, .offline)
    }

    func testFailingConditionsRecordTheRequest() async {
        service.condition = .offline
        _ = await failureCode()
        XCTAssertEqual(service.requestCount, 1)
        XCTAssertEqual(service.recordedRequests.first?.url?.absoluteString, "https://api.example.com/ping")
    }

    func testConditionIsAppliedBeforeStubsAndDoesNotConsumeSequentialResponses() async throws {
        service.stub(.get("/seq"), .json(#"{"n":1}"#), .json(#"{"n":2}"#))

        service.condition = .offline
        let offlineCode = await failureCode("/seq")
        XCTAssertEqual(offlineCode, .notConnectedToInternet)

        service.condition = .online
        let first = try await get("/seq")
        let second = try await get("/seq")
        XCTAssertEqual(String(data: first.body ?? Data(), encoding: .utf8), #"{"n":1}"#)
        XCTAssertEqual(String(data: second.body ?? Data(), encoding: .utf8), #"{"n":2}"#)
    }

    func testConditionAppliesEvenWhenNoStubMatches() async {
        service.condition = .timeout
        let code = await failureCode("/unstubbed")
        XCTAssertEqual(code, .timedOut)
    }

    // MARK: - Latency

    func testLatencyDelaysTheStubbedResponse() async throws {
        service.condition = .latency(0.2)

        let start = Date()
        let response = try await get()
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(response.statusCode, 200)
        XCTAssertGreaterThanOrEqual(elapsed, 0.18)
    }

    func testLatencyAddsToTheStubDelay() async throws {
        service.stub(.get("/slow"), .json("{}", delay: 0.1))
        service.condition = .latency(0.1)

        let start = Date()
        _ = try await get("/slow")
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.18)
    }

    func testNegativeLatencyIsTreatedAsZero() async throws {
        service.condition = .latency(-5)
        let response = try await get()
        XCTAssertEqual(response.statusCode, 200)
    }

    // MARK: - Flaky

    func testFlakyFailsTheGivenNumberOfTimesThenSucceeds() async throws {
        service.condition = .flaky(failures: 2)

        let first = await failureCode()
        let second = await failureCode()
        XCTAssertEqual(first, .networkConnectionLost)
        XCTAssertEqual(second, .networkConnectionLost)
        XCTAssertEqual(service.condition, .online)

        let response = try await get()
        XCTAssertEqual(response.statusCode, 200)
    }

    func testFlakyUsesTheGivenErrorCode() async {
        service.condition = .flaky(failures: 1, error: .timedOut)
        let code = await failureCode()
        XCTAssertEqual(code, .timedOut)
    }

    func testFlakyWithZeroOrNegativeFailuresIsOnline() async throws {
        service.condition = .flaky(failures: 0)
        XCTAssertEqual(service.condition, .online)
        service.condition = .flaky(failures: -3)
        XCTAssertEqual(service.condition, .online)
        let response = try await get()
        XCTAssertEqual(response.statusCode, 200)
    }

    func testFlakyDoesNotConsumeStubResponsesWhileFailing() async throws {
        service.stub(.get("/seq"), .json(#"{"n":1}"#), .json(#"{"n":2}"#))
        service.condition = .flaky(failures: 2)

        _ = await failureCode("/seq")
        _ = await failureCode("/seq")
        let first = try await get("/seq")
        XCTAssertEqual(String(data: first.body ?? Data(), encoding: .utf8), #"{"n":1}"#)
    }

    func testSettingFlakyAgainRestartsTheCount() async {
        service.condition = .flaky(failures: 1)
        _ = await failureCode()
        service.condition = .flaky(failures: 1)
        let code = await failureCode()
        XCTAssertEqual(code, .networkConnectionLost)
    }

    // MARK: - Runtime switching

    func testSwitchingConditionsMidTest() async throws {
        let online = try await get()
        XCTAssertEqual(online.statusCode, 200)

        service.condition = .offline
        let offline = await failureCode()
        XCTAssertEqual(offline, .notConnectedToInternet)

        service.condition = .dnsFailure
        let dns = await failureCode()
        XCTAssertEqual(dns, .cannotFindHost)

        service.condition = .online
        let recovered = try await get()
        XCTAssertEqual(recovered.statusCode, 200)
        XCTAssertEqual(service.requestCount, 4)
    }

    func testResetDoesNotChangeTheCondition() {
        service.condition = .offline
        service.reset()
        XCTAssertEqual(service.condition, .offline)
    }

    func testConditionIsEvaluatedWhenTheTaskIsCreated() async throws {
        let box = ResultBox()
        let task = service.dataTask(request: URLRequest(url: URL(string: "https://api.example.com/ping")!)) { data, response, error in
            box.set(data: data, response: response, error: error)
        }

        service.condition = .offline
        task.resume()

        let result = await box.wait()
        XCTAssertNil(result.error)
        XCTAssertEqual((result.response as? HTTPURLResponse)?.statusCode, 200)
    }

    // MARK: - Through the retry interceptor

    func testRetryRecoversFromAFlakyConnection() async throws {
        service.condition = .flaky(failures: 2)
        let retrying = NetworkProviderFactory.create(
            networkService: service,
            interceptors: [
                InterceptorFactory.retry(policy: RetryPolicy(maxRetries: 3, jitter: 0), sleep: { _ in })
            ]
        )

        let response = try await retrying.request(
            baseURL: baseURL,
            request: RequestFactory.create(path: "/ping", method: .get)
        )

        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(service.requestCount, 3)
    }

    func testRetryGivesUpWhileOffline() async {
        service.condition = .offline
        let retrying = NetworkProviderFactory.create(
            networkService: service,
            interceptors: [
                InterceptorFactory.retry(policy: RetryPolicy(maxRetries: 2, jitter: 0), sleep: { _ in })
            ]
        )

        let code: URLError.Code?
        do {
            let response = try await retrying.request(
                baseURL: baseURL,
                request: RequestFactory.create(path: "/ping", method: .get)
            )
            code = (response.error as? URLError)?.code
        } catch {
            code = (error as? URLError)?.code
        }

        // `notConnectedToInternet` is not a transient error for the default policy: no retry.
        XCTAssertEqual(code, .notConnectedToInternet)
        XCTAssertEqual(service.requestCount, 1)
    }

    // MARK: - Concurrency

    func testManyParallelRequestsWithAFlakyConnectionFailExactlyTheConfiguredCount() async {
        let total = 200
        let failures = 37
        let provider = self.provider!
        service.condition = .flaky(failures: failures)

        let failed = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<total {
                group.addTask {
                    await transportErrorCode(provider, "/ping") != nil
                }
            }
            var count = 0
            for await didFail in group where didFail {
                count += 1
            }
            return count
        }

        XCTAssertEqual(failed, failures)
        XCTAssertEqual(service.requestCount, total)
        XCTAssertEqual(service.condition, .online)
    }

    func testManyParallelRequestsWhileSwitchingConditions() async {
        let total = 300
        let provider = self.provider!
        let service = self.service!

        let results = await withTaskGroup(of: URLError.Code?.self) { group in
            for index in 0..<total {
                group.addTask {
                    if index % 10 == 0 {
                        service.condition = index % 20 == 0 ? .offline : .online
                    }
                    return await transportErrorCode(provider, "/ping")
                }
            }
            var codes: [URLError.Code?] = []
            for await code in group {
                codes.append(code)
            }
            return codes
        }

        XCTAssertEqual(results.count, total)
        XCTAssertEqual(service.requestCount, total)
        // Only the two outcomes of the two conditions are possible, nothing torn or lost.
        XCTAssertTrue(results.allSatisfy { $0 == .none || $0 == .some(.notConnectedToInternet) })
    }

    func testManyParallelRequestsAllSucceedOnline() async {
        let total = 200
        let provider = self.provider!
        let succeeded = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<total {
                group.addTask {
                    (try? await fetch(provider, "/ping").statusCode) == 200
                }
            }
            var count = 0
            for await ok in group where ok {
                count += 1
            }
            return count
        }
        XCTAssertEqual(succeeded, total)
    }
}

/// Collects the result of a completion handler.
private final class ResultBox: @unchecked Sendable {
    struct Result {
        var data: Data?
        var response: URLResponse?
        var error: Error?
    }

    private let lock = NSLock()
    private var result: Result?

    func set(data: Data?, response: URLResponse?, error: Error?) {
        lock.lock()
        result = Result(data: data, response: response, error: error)
        lock.unlock()
    }

    private func current() -> Result? {
        lock.lock()
        defer { lock.unlock() }
        return result
    }

    func wait(timeout: TimeInterval = 2) async -> Result {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let current = current() { return current }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return Result(error: URLError(.timedOut))
    }
}

private let testBaseURL = "https://api.example.com"

private func fetch(_ provider: NetworkProvider, _ path: String) async throws -> Response {
    try await provider.request(
        baseURL: testBaseURL,
        request: RequestFactory.create(path: path, method: .get)
    )
}

/// Performs a request and returns the transport error code, or nil when it succeeded.
private func transportErrorCode(_ provider: NetworkProvider, _ path: String) async -> URLError.Code? {
    do {
        let response = try await fetch(provider, path)
        return (response.error as? URLError)?.code
    } catch {
        return (error as? URLError)?.code
    }
}
