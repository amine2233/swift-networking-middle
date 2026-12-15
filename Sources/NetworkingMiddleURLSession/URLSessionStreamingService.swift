import AnyCodable
import Foundation
import NetworkingMiddle
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A ``NetworkStreamingService`` backed by `URLSession`.
///
/// `URLSession.bytes(for:)` exists on Apple platforms only, so the adapter uses a
/// `URLSessionDataDelegate` (`didReceive response` / `didReceive data`) which behaves the same on
/// Apple platforms and on Linux (`FoundationNetworking`).
///
/// - Cancellation: cancelling the task awaiting ``stream(request:)`` cancels the network task; once
///   the head is returned, cancelling the task iterating ``StreamResponse/body`` (or dropping its
///   iterator) cancels it too.
/// - Back-pressure: `URLSession` pushes data as it arrives and offers no demand signal, so the body
///   buffers unboundedly if the consumer is slower than the network. Consume promptly.
/// - The service owns its `URLSession` (a delegate can not be attached to a shared session before
///   iOS 15 / macOS 12) and lets running streams finish when it is deallocated.
public final class URLSessionStreamingService: NetworkStreamingService, Sendable {
    private let session: URLSession
    private let delegate: StreamingSessionDelegate

    /// Creates a service.
    ///
    /// - Parameter configuration: The session configuration. `timeoutIntervalForRequest` is the maximum
    ///   idle time between two chunks; `timeoutIntervalForResource` bounds the whole stream, so raise it
    ///   for long-lived streams (the default is 7 days).
    public init(configuration: URLSessionConfiguration = .default) {
        let delegate = StreamingSessionDelegate()
        self.delegate = delegate
        self.session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    public func stream(request: URLRequest) async throws -> StreamResponse {
        let handle = TaskHandle()
        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let task = session.dataTask(with: request)
                    delegate.register(task: task, request: request, head: continuation)
                    handle.set(task)
                    task.resume()
                }
            } onCancel: {
                handle.cancel()
            }
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            throw error
        }
    }
}

/// Holds the task so it can be cancelled from `onCancel`, even if cancellation happens before the task exists.
private final class TaskHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionTask?
    private var cancelled = false

    func set(_ task: URLSessionTask) {
        lock.lock()
        defer { lock.unlock() }
        self.task = task
        if cancelled { task.cancel() }
    }

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        cancelled = true
        task?.cancel()
    }
}

private final class StreamingSessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private struct State {
        let request: URLRequest
        var head: CheckedContinuation<StreamResponse, Error>?
        var body: AsyncThrowingStream<Data, Error>.Continuation?
    }

    private let lock = NSLock()
    private var states: [Int: State] = [:]

    func register(
        task: URLSessionTask,
        request: URLRequest,
        head: CheckedContinuation<StreamResponse, Error>
    ) {
        lock.lock()
        defer { lock.unlock() }
        states[task.taskIdentifier] = State(request: request, head: head)
    }

    // MARK: URLSessionDataDelegate

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            finishHead(of: dataTask, with: .failure(NetworkStreamError.invalidResponse))
            completionHandler(.cancel)
            return
        }

        var continuation: AsyncThrowingStream<Data, Error>.Continuation!
        let body = AsyncThrowingStream<Data, Error>(bufferingPolicy: .unbounded) { continuation = $0 }
        // Consumer cancelled (task cancelled or iterator dropped) → stop the transfer.
        continuation.onTermination = { @Sendable termination in
            if case .cancelled = termination { dataTask.cancel() }
        }

        lock.lock()
        let state = states[dataTask.taskIdentifier]
        states[dataTask.taskIdentifier]?.head = nil
        states[dataTask.taskIdentifier]?.body = continuation
        lock.unlock()

        guard let state, let head = state.head else {
            continuation.finish()
            completionHandler(.cancel)
            return
        }

        head.resume(returning: StreamResponse(
            request: state.request,
            statusCode: http.statusCode,
            headers: http.allHeaderFields.reduce(into: [:]) { $0[$1.key] = AnyCodable($1.value) },
            body: body
        ))
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        let body = states[dataTask.taskIdentifier]?.body
        lock.unlock()
        body?.yield(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let state = states.removeValue(forKey: task.taskIdentifier)
        lock.unlock()

        if let head = state?.head {
            // Failed before the response head: the call to `stream(request:)` throws.
            head.resume(throwing: error ?? NetworkStreamError.invalidResponse)
        } else if let error {
            state?.body?.finish(throwing: error)
        } else {
            state?.body?.finish()
        }
    }

    private func finishHead(of task: URLSessionTask, with result: Result<StreamResponse, Error>) {
        lock.lock()
        let head = states[task.taskIdentifier]?.head
        states[task.taskIdentifier]?.head = nil
        lock.unlock()
        head?.resume(with: result)
    }
}
