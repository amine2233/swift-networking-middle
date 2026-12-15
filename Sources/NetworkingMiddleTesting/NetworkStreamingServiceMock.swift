import AnyCodable
public import Foundation
public import NetworkingMiddle
#if canImport(FoundationNetworking)
public import FoundationNetworking
#endif

/// A scriptable ``NetworkStreamingService`` for unit tests: no network, no timing flakiness.
///
/// ```swift
/// let service = NetworkStreamingServiceMock(
///     statusCode: 200,
///     script: [.chunk("data: hello\n\n"), .chunk("data: world\n\n")]
/// )
/// let provider = NetworkProviderFactory.createStreaming(
///     networkService: URLSession.shared,
///     streamingService: service
/// )
/// ```
public final class NetworkStreamingServiceMock: NetworkStreamingService, @unchecked Sendable {
    /// One step of the scripted body.
    public enum Step: Sendable {
        /// Emits a chunk.
        case chunk(Data)
        /// Fails the body with an error.
        case fail(any Error)
        /// Never finishes: the body stays open until the consumer cancels. Use it to test cancellation.
        case hold

        /// Emits a UTF-8 chunk.
        public static func chunk(_ string: String) -> Step { .chunk(Data(string.utf8)) }
    }

    private let lock = NSLock()
    private var _requests: [URLRequest] = []
    private var _cancelledCount = 0
    private var _finishedCount = 0

    /// The status code of the response head.
    public var statusCode: Int
    /// The headers of the response head.
    public var headers: [String: String]
    /// The scripted body. The body finishes normally after the last step, unless it ends with `.hold`
    /// or `.fail`.
    public var script: [Step]
    /// When set, `stream(request:)` throws this error instead of returning a head.
    public var openError: (any Error)?

    /// Creates a mock.
    public init(
        statusCode: Int = 200,
        headers: [String: String] = [:],
        script: [Step] = [],
        openError: (any Error)? = nil
    ) {
        self.statusCode = statusCode
        self.headers = headers
        self.script = script
        self.openError = openError
    }

    /// The requests received, in order.
    public var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return _requests
    }

    /// The number of bodies terminated by a consumer cancellation.
    public var cancelledCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _cancelledCount
    }

    /// The number of bodies that ended without cancellation (completed or failed).
    public var finishedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _finishedCount
    }

    public func stream(request: URLRequest) async throws -> StreamResponse {
        let (script, statusCode, headers, openError) = record(request)

        try Task.checkCancellation()
        if let openError { throw openError }

        let body = AsyncThrowingStream<Data, Error>(bufferingPolicy: .unbounded) { continuation in
            continuation.onTermination = { [weak self] termination in
                if case .cancelled = termination {
                    self?.recordTermination(wasCancelled: true)
                } else {
                    self?.recordTermination(wasCancelled: false)
                }
            }
            for step in script {
                switch step {
                case let .chunk(data):
                    continuation.yield(data)
                case let .fail(error):
                    continuation.finish(throwing: error)
                    return
                case .hold:
                    return
                }
            }
            continuation.finish()
        }

        return StreamResponse(
            request: request,
            statusCode: statusCode,
            headers: headers.reduce(into: [:]) { $0[$1.key] = AnyCodable($1.value) },
            body: body
        )
    }

    private func record(_ request: URLRequest) -> ([Step], Int, [String: String], (any Error)?) {
        lock.lock()
        defer { lock.unlock() }
        _requests.append(request)
        return (script, statusCode, headers, openError)
    }

    private func recordTermination(wasCancelled: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if wasCancelled { _cancelledCount += 1 } else { _finishedCount += 1 }
    }
}
