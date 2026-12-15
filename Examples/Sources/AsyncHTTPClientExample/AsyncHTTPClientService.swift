import AsyncHTTPClient
import Foundation
import NIOCore
import NIOFoundationCompat
import NIOHTTP1
import NetworkingMiddle
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// An adapter implementing the NetworkingMiddle contracts on top of AsyncHTTPClient's `HTTPClient`:
///
/// - `NetworkService`: the completion-handler contract used by `provider.request(...)`
///   (the body is collected in memory, up to `maxBodySize`),
/// - `NetworkStreamingService`: the streaming contract used by `provider.stream(...)`, the
///   `response.body` `AsyncSequence` of `ByteBuffer`s is bridged to an `AsyncThrowingStream<Data, Error>`.
///
/// The adapter does **not** own the `HTTPClient`: whoever created it shuts it down (see `main.swift`).
final class AsyncHTTPClientService: NetworkService, NetworkStreamingService {
    private let client: HTTPClient
    private let timeout: TimeAmount
    private let streamTimeout: TimeAmount
    private let maxBodySize: Int

    /// - Parameters:
    ///   - timeout: the deadline of a regular (buffered) request.
    ///   - streamTimeout: the deadline of a whole stream. The AsyncHTTPClient deadline also covers the
    ///     body, so it must be generous for long-lived streams.
    ///   - maxBodySize: the maximum size of a buffered body.
    init(
        client: HTTPClient,
        timeout: TimeAmount = .seconds(30),
        streamTimeout: TimeAmount = .hours(1),
        maxBodySize: Int = 10 * 1024 * 1024
    ) {
        self.client = client
        self.timeout = timeout
        self.streamTimeout = streamTimeout
        self.maxBodySize = maxBodySize
    }

    // MARK: NetworkService (buffered)

    func dataTask(
        request: URLRequest,
        completionHandler: @escaping @Sendable (Data?, URLResponse?, Error?) -> Void
    ) -> NetworkTask {
        let client = client
        let timeout = timeout
        let maxBodySize = maxBodySize
        return AsyncHTTPClientTask {
            do {
                let response = try await client.execute(try request.asHTTPClientRequest(), timeout: timeout)
                let body = try await response.body.collect(upTo: maxBodySize)
                completionHandler(Data(buffer: body), response.asHTTPURLResponse(for: request), nil)
            } catch {
                completionHandler(nil, nil, error)
            }
        }
    }

    func dataTask(
        url: URL,
        completionHandler: @escaping @Sendable (Data?, URLResponse?, Error?) -> Void
    ) -> NetworkTask {
        dataTask(request: URLRequest(url: url), completionHandler: completionHandler)
    }

    // MARK: NetworkStreamingService

    func stream(request: URLRequest) async throws -> StreamResponse {
        // Awaiting the head: cancelling the calling task cancels the request.
        let response = try await client.execute(try request.asHTTPClientRequest(), timeout: streamTimeout)

        let body = AsyncThrowingStream<Data, Error> { continuation in
            let pump = Task {
                do {
                    for try await buffer in response.body {
                        continuation.yield(Data(buffer: buffer))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            // The consumer cancelled (task cancelled or loop left): cancelling the task that iterates
            // `response.body` makes AsyncHTTPClient abort the request.
            continuation.onTermination = { _ in pump.cancel() }
        }

        return StreamResponse(
            request: request,
            statusCode: Int(response.status.code),
            headers: Dictionary(response.headers.map { ($0.name, $0.value) }, uniquingKeysWith: { "\($0), \($1)" }),
            body: body
        )
    }
}

/// Bridges a `Task` to the `NetworkTask` contract (`resume()` starts it, `cancel()` cancels it).
private final class AsyncHTTPClientTask: NetworkTask, @unchecked Sendable {
    private let lock = NSLock()
    private var work: (@Sendable () async -> Void)?
    private var task: Task<Void, Never>?
    private var cancelled = false

    init(_ work: @escaping @Sendable () async -> Void) {
        self.work = work
    }

    func resume() {
        lock.lock()
        defer { lock.unlock() }
        guard task == nil, !cancelled, let work else { return }
        task = Task { await work() }
        self.work = nil
    }

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        cancelled = true
        task?.cancel()
    }
}

// MARK: - Conversions

extension URLRequest {
    fileprivate func asHTTPClientRequest() throws -> HTTPClientRequest {
        guard let url else { throw URLError(.badURL) }
        var request = HTTPClientRequest(url: url.absoluteString)
        request.method = HTTPMethod(rawValue: httpMethod ?? "GET")
        for (name, value) in allHTTPHeaderFields ?? [:] {
            request.headers.add(name: name, value: value)
        }
        if let httpBody {
            request.body = .bytes(httpBody)
        }
        return request
    }
}

extension HTTPClientResponse {
    fileprivate func asHTTPURLResponse(for request: URLRequest) -> HTTPURLResponse? {
        guard let url = request.url else { return nil }
        let fields = Dictionary(headers.map { ($0.name, $0.value) }, uniquingKeysWith: { "\($0), \($1)" })
        return HTTPURLResponse(
            url: url,
            statusCode: Int(status.code),
            httpVersion: "HTTP/\(version.major).\(version.minor)",
            headerFields: fields
        )
    }
}
