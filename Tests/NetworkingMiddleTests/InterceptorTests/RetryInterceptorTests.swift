import AnyCodable
import XCTest
@testable import NetworkingMiddle
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private func stub(
    _ status: Int,
    headers: [AnyHashable: AnyCodable] = [:],
    error: Error? = nil
) -> ResponseDefault {
    ResponseDefault(request: .empty, statusCode: status, headers: headers, error: error)
}

private let noJitter = RetryPolicy(initialDelay: 1, multiplier: 2, maxDelay: 30, jitter: 0)

private actor Recorder {
    var calls = 0
    var delays: [TimeInterval] = []

    func call() -> Int {
        calls += 1
        return calls
    }

    func record(_ delay: TimeInterval) { delays.append(delay) }
}

private func runRetry(
    policy: RetryPolicy,
    method: HTTPMethod = .get,
    recorder: Recorder,
    script: @escaping @Sendable (Int) throws -> any Response
) async throws -> any Response {
    let interceptor = RetryInterceptor(policy: policy) { await recorder.record($0) }
    let request = RequestFactory.create(path: "/x", method: method)
    return try await interceptor.intercept(baseURL: "https://example.com", request: request) { _, _ in
        try script(await recorder.call())
    }
}

final class RetryInterceptorTests: XCTestCase {
    func testRetriesServerErrorsThenSucceeds() async throws {
        let recorder = Recorder()
        let result = try await runRetry(policy: noJitter, recorder: recorder) { call in
            stub(call < 3 ? 503 : 200)
        }
        let calls = await recorder.calls
        let delays = await recorder.delays
        XCTAssertEqual(result.statusCode, 200)
        XCTAssertEqual(calls, 3)
        XCTAssertEqual(delays, [1, 2])
    }

    func testReturnsLastResponseWhenRetriesExhausted() async throws {
        let recorder = Recorder()
        let result = try await runRetry(policy: RetryPolicy(maxRetries: 2, jitter: 0), recorder: recorder) { _ in
            stub(500)
        }
        let calls = await recorder.calls
        XCTAssertEqual(result.statusCode, 500)
        XCTAssertEqual(calls, 3)
    }

    func testDoesNotRetryClientErrors() async throws {
        let recorder = Recorder()
        let result = try await runRetry(policy: noJitter, recorder: recorder) { _ in stub(404) }
        let calls = await recorder.calls
        XCTAssertEqual(result.statusCode, 404)
        XCTAssertEqual(calls, 1)
    }

    func testDoesNotRetryNonIdempotentMethodByDefault() async throws {
        let recorder = Recorder()
        _ = try await runRetry(policy: noJitter, method: .post, recorder: recorder) { _ in stub(503) }
        let calls = await recorder.calls
        XCTAssertEqual(calls, 1)
    }

    func testRetriesPostWhenOptedIn() async throws {
        let recorder = Recorder()
        var policy = noJitter
        policy.retryableMethods.insert("POST")
        _ = try await runRetry(policy: policy, method: .post, recorder: recorder) { call in
            stub(call == 1 ? 502 : 201)
        }
        let calls = await recorder.calls
        XCTAssertEqual(calls, 2)
    }

    func testRetriesTransientTransportErrorReturnedInResponse() async throws {
        let recorder = Recorder()
        let result = try await runRetry(policy: noJitter, recorder: recorder) { call in
            call == 1 ? stub(499, error: URLError(.timedOut)) : stub(200)
        }
        let calls = await recorder.calls
        XCTAssertEqual(result.statusCode, 200)
        XCTAssertEqual(calls, 2)
    }

    func testRetriesThrownTransientErrorAndRethrowsNonTransient() async throws {
        let recorder = Recorder()
        let result = try await runRetry(policy: noJitter, recorder: recorder) { call in
            if call == 1 { throw URLError(.networkConnectionLost) }
            return stub(200)
        }
        XCTAssertEqual(result.statusCode, 200)

        let other = Recorder()
        do {
            _ = try await runRetry(policy: noJitter, recorder: other) { _ in throw URLError(.badURL) }
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .badURL)
        }
        let calls = await other.calls
        XCTAssertEqual(calls, 1)
    }

    func testHonoursRetryAfterHeaderAndCapsIt() async throws {
        let recorder = Recorder()
        var policy = noJitter
        policy.maxDelay = 10
        _ = try await runRetry(policy: policy, recorder: recorder) { call in
            switch call {
            case 1: stub(429, headers: ["Retry-After": AnyCodable("3")])
            case 2: stub(503, headers: ["retry-after": AnyCodable("120")])
            default: stub(200)
            }
        }
        let delays = await recorder.delays
        XCTAssertEqual(delays, [3, 10])
    }

    func testBackoffIsCappedAndJittered() {
        let policy = RetryPolicy(initialDelay: 1, multiplier: 2, maxDelay: 5, jitter: 0.5)
        XCTAssertEqual(policy.delay(forRetry: 0, jitterSample: 0), 1)
        XCTAssertEqual(policy.delay(forRetry: 1, jitterSample: 0), 2)
        XCTAssertEqual(policy.delay(forRetry: 10, jitterSample: 0), 5)
        XCTAssertEqual(policy.delay(forRetry: 10, jitterSample: 1), 2.5)
    }

    func testParsesRetryAfterHTTPDate() {
        let policy = RetryPolicy()
        let now = Date(timeIntervalSince1970: 1_700_000_000) // Tue, 14 Nov 2023 22:13:20 GMT
        let seconds = policy.retryAfter(
            response: stub(503, headers: ["Retry-After": AnyCodable("Tue, 14 Nov 2023 22:13:50 GMT")]),
            now: now
        )
        XCTAssertEqual(seconds, 30)
    }

    func testCancellationStopsRetries() async {
        let recorder = Recorder()
        let task = Task {
            try await runRetry(policy: noJitter, recorder: recorder) { _ in stub(503) }
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        let calls = await recorder.calls
        XCTAssertEqual(calls, 0)
    }
}
