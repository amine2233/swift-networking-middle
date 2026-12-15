import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import NetworkingMiddle

/// Errors produced by the mock itself, as opposed to errors configured in a stub.
public enum MockNetworkServiceError: Error, LocalizedError, Sendable, Equatable {
    /// No registered stub matched the request.
    case noStubMatched(method: String, url: String)

    public var errorDescription: String? {
        switch self {
        case let .noStubMatched(method, url):
            "No stub matched \(method) \(url)"
        }
    }
}

/// A NetworkService test double that answers stubbed responses instead of hitting the network.
///
/// It plugs into the real pipeline, so modifiers, interceptors, status validation and decoding
/// run unchanged:
///
/// ```swift
/// let service = MockNetworkService()
/// service.stub(.get("/users/1"), MockResponse.json(#"{"id": 1}"#))
///
/// let provider = NetworkProviderFactory.create(networkService: service)
/// let response = try await provider.request(
///     baseURL: "https://api.example.com",
///     request: RequestFactory.create(path: "/users/1", method: .get)
/// )
/// ```
///
/// Behavior:
/// - The most recently registered matching stub wins, so a test can override a shared stub.
/// - A stub registered with several responses replies with them in order and repeats the last one.
/// - Stubs are matched and evaluated when the task is created; the completion handler runs
///   asynchronously, on resume, after the stub delay. Cancelling a resumed task delivers
///   URLError.cancelled.
/// - Every request is recorded, resumed or not.
public final class MockNetworkService: NetworkService, @unchecked Sendable {
    private final class Stub {
        let matcher: MockRequestMatcher
        let responses: [MockResponse]
        let handler: (@Sendable (URLRequest) throws -> MockResponse)?
        var nextResponseIndex = 0
        var hitCount = 0

        init(
            matcher: MockRequestMatcher,
            responses: [MockResponse],
            handler: (@Sendable (URLRequest) throws -> MockResponse)?
        ) {
            self.matcher = matcher
            self.responses = responses
            self.handler = handler
        }
    }

    private let lock = NSLock()
    private let queue: DispatchQueue
    private var stubs: [Stub] = []
    private var recorded: [URLRequest] = []

    /// Creates an empty mock.
    ///
    /// - Parameter queue: The queue on which completion handlers are called.
    public init(
        queue: DispatchQueue = DispatchQueue(
            label: "NetworkingMiddleConnectionMock",
            attributes: .concurrent
        )
    ) {
        self.queue = queue
    }

    // MARK: - Stubbing

    /// Registers a stub that replies with the given responses, in order.
    ///
    /// The last response is repeated once all responses have been used.
    @discardableResult
    public func stub(_ matcher: MockRequestMatcher, _ responses: MockResponse...) -> Self {
        precondition(!responses.isEmpty, "A stub needs at least one response")
        lock.lock()
        defer { lock.unlock() }
        stubs.append(Stub(matcher: matcher, responses: responses, handler: nil))
        return self
    }

    /// Registers a stub whose response is computed for each request.
    ///
    /// Throwing from the handler delivers that error through the completion handler.
    @discardableResult
    public func stub(
        _ matcher: MockRequestMatcher,
        _ handler: @escaping @Sendable (URLRequest) throws -> MockResponse
    ) -> Self {
        lock.lock()
        defer { lock.unlock() }
        stubs.append(Stub(matcher: matcher, responses: [], handler: handler))
        return self
    }

    /// Removes every stub and every recorded request.
    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        stubs.removeAll()
        recorded.removeAll()
    }

    /// Removes every stub, keeping the recorded requests.
    public func removeAllStubs() {
        lock.lock()
        defer { lock.unlock() }
        stubs.removeAll()
    }

    /// Removes every recorded request, keeping the stubs.
    public func clearRecordedRequests() {
        lock.lock()
        defer { lock.unlock() }
        recorded.removeAll()
    }

    // MARK: - Inspection

    /// All requests received by the mock, in arrival order.
    public var recordedRequests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    /// The number of requests received by the mock.
    public var requestCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return recorded.count
    }

    /// The number of registered stubs.
    public var stubCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return stubs.count
    }

    /// The recorded requests that match the given matcher.
    public func recordedRequests(matching matcher: MockRequestMatcher) -> [URLRequest] {
        recordedRequests.filter(matcher.matches)
    }

    /// Waits until at least the given number of requests has been recorded.
    ///
    /// - Parameters:
    ///   - count: The number of requests to wait for.
    ///   - timeout: The maximum time to wait, in seconds.
    /// - Returns: True when the count is reached before the timeout, false otherwise.
    public func waitForRequests(_ count: Int, timeout: TimeInterval = 1) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if requestCount >= count {
                return true
            }
            if Date() >= deadline {
                return false
            }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    // MARK: - NetworkService

    public func dataTask(
        request: URLRequest,
        completionHandler: @escaping @Sendable (Data?, URLResponse?, Error?) -> Void
    ) -> NetworkTask {
        makeTask(for: request, completionHandler: completionHandler)
    }

    public func dataTask(
        url: URL,
        completionHandler: @escaping @Sendable (Data?, URLResponse?, Error?) -> Void
    ) -> NetworkTask {
        makeTask(for: URLRequest(url: url), completionHandler: completionHandler)
    }

    // MARK: - Private

    private func makeTask(
        for request: URLRequest,
        completionHandler: @escaping @Sendable (Data?, URLResponse?, Error?) -> Void
    ) -> NetworkTask {
        lock.lock()
        recorded.append(request)
        lock.unlock()

        let response = resolve(request)

        return MockNetworkTask(
            queue: queue,
            delay: response.delay,
            request: request,
            response: response,
            completionHandler: completionHandler
        )
    }

    private func resolve(_ request: URLRequest) -> MockResponse {
        lock.lock()
        let stub = stubs.last { $0.matcher.matches(request) }
        var handler: (@Sendable (URLRequest) throws -> MockResponse)?
        var response: MockResponse?

        if let stub {
            stub.hitCount += 1
            if let stubHandler = stub.handler {
                handler = stubHandler
            } else {
                let index = min(stub.nextResponseIndex, stub.responses.count - 1)
                response = stub.responses[index]
                stub.nextResponseIndex = min(index + 1, stub.responses.count - 1)
            }
        }
        lock.unlock()

        if let handler {
            do {
                return try handler(request)
            } catch {
                return .failure(error)
            }
        }

        if let response {
            return response
        }

        return .failure(
            MockNetworkServiceError.noStubMatched(
                method: request.httpMethod ?? "GET",
                url: request.url?.absoluteString ?? "<nil>"
            )
        )
    }
}

private final class MockNetworkTask: NetworkTask, @unchecked Sendable {
    private enum State {
        case created
        case resumed
        case completed
        case cancelled
    }

    private let lock = NSLock()
    private let queue: DispatchQueue
    private let delay: TimeInterval
    private let request: URLRequest
    private let response: MockResponse
    private let completionHandler: @Sendable (Data?, URLResponse?, Error?) -> Void
    private var state: State = .created
    private var workItem: DispatchWorkItem?

    init(
        queue: DispatchQueue,
        delay: TimeInterval,
        request: URLRequest,
        response: MockResponse,
        completionHandler: @escaping @Sendable (Data?, URLResponse?, Error?) -> Void
    ) {
        self.queue = queue
        self.delay = delay
        self.request = request
        self.response = response
        self.completionHandler = completionHandler
    }

    func resume() {
        lock.lock()
        guard state == .created else {
            lock.unlock()
            return
        }
        state = .resumed
        let item = DispatchWorkItem { [weak self] in
            self?.fire()
        }
        workItem = item
        lock.unlock()

        if delay > 0 {
            queue.asyncAfter(deadline: .now() + delay, execute: item)
        } else {
            queue.async(execute: item)
        }
    }

    func cancel() {
        lock.lock()
        guard state != .completed, state != .cancelled else {
            lock.unlock()
            return
        }
        let wasResumed = state == .resumed
        state = .cancelled
        workItem?.cancel()
        workItem = nil
        lock.unlock()

        if wasResumed {
            let handler = completionHandler
            queue.async {
                handler(nil, nil, URLError(.cancelled))
            }
        }
    }

    private func fire() {
        lock.lock()
        guard state == .resumed else {
            lock.unlock()
            return
        }
        state = .completed
        lock.unlock()

        if let error = response.error {
            completionHandler(nil, nil, error)
            return
        }

        guard let url = request.url else {
            completionHandler(nil, nil, URLError(.badURL))
            return
        }

        var headers = response.headers
        if let body = response.body,
           !headers.keys.contains(where: { $0.caseInsensitiveCompare("Content-Length") == .orderedSame }) {
            headers["Content-Length"] = String(body.count)
        }

        let urlResponse = HTTPURLResponse(
            url: url,
            statusCode: response.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        )
        completionHandler(response.body, urlResponse, nil)
    }
}
