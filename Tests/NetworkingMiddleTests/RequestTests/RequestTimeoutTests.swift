import XCTest
@testable import NetworkingMiddle
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Records the `URLRequest`s it receives and answers `200` without touching the network.
private final class CapturingService: NetworkService, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [URLRequest] = []

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return _requests
    }

    private struct Task: NetworkTask {
        let onResume: @Sendable () -> Void
        func resume() { onResume() }
        func cancel() {}
    }

    func dataTask(
        request: URLRequest,
        completionHandler: @escaping @Sendable (Data?, URLResponse?, Error?) -> Void
    ) -> NetworkTask {
        lock.lock()
        _requests.append(request)
        lock.unlock()
        return Task {
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )
            completionHandler(Data(), response, nil)
        }
    }

    func dataTask(
        url: URL,
        completionHandler: @escaping @Sendable (Data?, URLResponse?, Error?) -> Void
    ) -> NetworkTask {
        dataTask(request: URLRequest(url: url), completionHandler: completionHandler)
    }
}

final class RequestTimeoutTests: XCTestCase {
    func testDefaultsToURLSessionTimeout() async throws {
        let request = RequestFactory.create(path: "/a", method: .get)
        XCTAssertNil(request.timeoutInterval)
        let urlRequest = try await request.asURLRequest(baseURL: "https://example.com")
        XCTAssertEqual(urlRequest.timeoutInterval, 60)
    }

    func testFactoryTimeoutIsAppliedToURLRequest() async throws {
        let request = RequestFactory.create(path: "/a", method: .get, timeoutInterval: 3)
        let urlRequest = try await request.asURLRequest(baseURL: "https://example.com")
        XCTAssertEqual(urlRequest.timeoutInterval, 3)
    }

    func testTimeoutSurvivesHeaderMutationAndTypeErasure() async throws {
        let request = RequestFactory.create(path: "/a", method: .get)
            .timeout(7)
            .authorised(bearer: "token")
            .set("1", forHttpHeaderKey: "X-Test")
        XCTAssertEqual(request.timeoutInterval, 7)
        XCTAssertEqual(request.toAnyRequest().timeoutInterval, 7)
        XCTAssertEqual(request.timeout(nil).timeoutInterval, nil)
    }

    func testDefaultTimeoutModifierOnlyFillsMissingTimeout() throws {
        let modifier = RequestModifierFactory.defaultTimeout(10)

        var plain: Request = RequestFactory.create(path: "/a", method: .get)
        try modifier.modify(baseURL: "https://example.com", request: &plain)
        XCTAssertEqual(plain.timeoutInterval, 10)

        var explicit: Request = RequestFactory.create(path: "/a", method: .get, timeoutInterval: 2)
        try modifier.modify(baseURL: "https://example.com", request: &explicit)
        XCTAssertEqual(explicit.timeoutInterval, 2)
    }

    func testProviderSendsTimeoutToNetworkService() async throws {
        let service = CapturingService()
        let provider = NetworkProviderFactory.create(
            networkService: service,
            modifiers: [RequestModifierFactory.defaultTimeout(10)]
        )

        _ = try await provider.request(
            baseURL: "https://example.com",
            request: RequestFactory.create(path: "/default", method: .get)
        )
        _ = try await provider.request(
            baseURL: "https://example.com",
            request: RequestFactory.create(path: "/custom", method: .get).timeout(1.5)
        )

        XCTAssertEqual(service.requests.map(\.timeoutInterval), [10, 1.5])
    }
}
