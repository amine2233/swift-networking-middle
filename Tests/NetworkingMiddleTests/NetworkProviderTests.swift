import XCTest
@testable import NetworkingMiddle
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private actor Trace {
    private(set) var events: [String] = []
    func add(_ event: String) { events.append(event) }
}

private struct TraceInterceptor: Interceptor {
    let name: String
    let trace: Trace

    func intercept(baseURL: String, request: Request, next: Interceptor.Next) async throws -> Response {
        await trace.add("\(name):before")
        let response = try await next(baseURL, request)
        await trace.add("\(name):after")
        return response
    }
}

private struct TraceModifier: RequestModifier {
    let header: String

    func modify(baseURL: String, request: inout Request) throws {
        let previous = request.headers["X-Order"].map { $0 + "," } ?? ""
        request = request.set(previous + header, forHttpHeaderKey: "X-Order")
    }
}

final class NetworkProviderTests: XCTestCase {
    private let baseURL = "https://example.com/api"

    private func get(_ path: String = "/users") -> Request {
        RequestFactory.create(path: path, method: .get)
    }

    func testModifiersAreAppliedInOrderBeforeSending() async throws {
        let service = StubNetworkService()
        let provider = NetworkProviderFactory.create(
            networkService: service,
            modifiers: [TraceModifier(header: "first"), TraceModifier(header: "second")]
        )

        _ = try await provider.request(baseURL: baseURL, request: get())

        XCTAssertEqual(service.requests.first?.value(forHTTPHeaderField: "X-Order"), "first,second")
        XCTAssertEqual(service.requests.first?.url?.absoluteString, "https://example.com/api/users")
    }

    func testFirstInterceptorIsTheOutermost() async throws {
        let trace = Trace()
        let provider = NetworkProviderFactory.create(
            networkService: StubNetworkService(),
            interceptors: [TraceInterceptor(name: "A", trace: trace), TraceInterceptor(name: "B", trace: trace)]
        )

        _ = try await provider.request(baseURL: baseURL, request: get())

        let events = await trace.events
        XCTAssertEqual(events, ["A:before", "B:before", "B:after", "A:after"])
    }

    func testModifyRequestsAndInterceptReturnNewProvidersWithoutMutatingTheOriginal() async throws {
        let service = StubNetworkService()
        let original = NetworkProviderFactory.create(networkService: service)
        let derived = original
            .modifyRequests { _, request in request = request.set("1", forHttpHeaderKey: "X-Derived") }

        _ = try await original.request(baseURL: baseURL, request: get())
        _ = try await derived.request(baseURL: baseURL, request: get())

        XCTAssertNil(service.requests[0].value(forHTTPHeaderField: "X-Derived"))
        XCTAssertEqual(service.requests[1].value(forHTTPHeaderField: "X-Derived"), "1")
    }

    func testInterceptorCanShortCircuitWithoutHittingTheNetwork() async throws {
        let service = StubNetworkService()
        let provider = NetworkProviderFactory.create(networkService: service)
            .intercept { _, request, _ in
                ResponseDefault(request: .empty, statusCode: 418, body: Data("cached".utf8))
            }

        let response = try await provider.request(baseURL: baseURL, request: get())

        XCTAssertEqual(response.statusCode, 418)
        XCTAssertTrue(service.requests.isEmpty)
    }

    func testModifierErrorIsThrownAndNothingIsSent() async {
        struct Boom: Error {}
        let service = StubNetworkService()
        let provider = NetworkProviderFactory.create(networkService: service)
            .modifyRequests { _, _ in throw Boom() }

        do {
            _ = try await provider.request(baseURL: baseURL, request: get())
            XCTFail("Expected an error")
        } catch {
            XCTAssertTrue(error is Boom)
        }
        XCTAssertTrue(service.requests.isEmpty)
    }

    func testHTTPAnswerIsMappedToResponse() async throws {
        let service = StubNetworkService(.http(status: 201, body: Data("ok".utf8), headers: ["X-Test": "yes"]))
        let provider = NetworkProviderFactory.create(networkService: service)

        let response = try await provider.request(baseURL: baseURL, request: get())

        XCTAssertEqual(response.statusCode, 201)
        XCTAssertEqual(response.body, Data("ok".utf8))
        XCTAssertNil(response.error)
        XCTAssertEqual(response.headers["X-Test"]?.value as? String, "yes")
    }

    func testTransportErrorIsReturnedInsideTheResponse() async throws {
        let provider = NetworkProviderFactory.create(
            networkService: StubNetworkService(.failure(URLError(.notConnectedToInternet)))
        )

        let response = try await provider.request(baseURL: baseURL, request: get())

        XCTAssertEqual((response.error as? URLError)?.code, .notConnectedToInternet)
        XCTAssertThrowsError(try response.validate())
    }

    func testNonHTTPResponseBecomesClientError() async throws {
        let provider = NetworkProviderFactory.create(networkService: StubNetworkService(.nonHTTP))

        let response = try await provider.request(baseURL: baseURL, request: get())

        guard case .client = response.error as? APIError else {
            return XCTFail("Unexpected error \(String(describing: response.error))")
        }
    }

    func testCancellingTheTaskCancelsTheUnderlyingNetworkTask() async throws {
        let service = StubNetworkService(.hangUntilCancelled)
        let provider = NetworkProviderFactory.create(networkService: service)

        let url = baseURL
        let request = get()
        let task = Task { try await provider.request(baseURL: url, request: request) }
        while service.requests.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
        task.cancel()

        let response = try await task.value
        XCTAssertEqual((response.error as? URLError)?.code, .cancelled)
        XCTAssertEqual(service.cancelledTasks, 1)
    }
}
