import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The low level contract of a transport able to stream an HTTP response body.
///
/// It is the streaming counterpart of ``NetworkService``. The core module only knows this contract;
/// implementations (URLSession, AsyncHTTPClient, mocks…) live in the infrastructure layer.
///
/// ## Contract
///
/// - The call **suspends until the response head is received** (status code + headers), then returns a
///   ``StreamResponse`` whose ``StreamResponse/body`` keeps delivering chunks.
/// - The service must **not** validate the status code: the provider does it (see
///   ``NetworkClientConfiguration/Streaming``).
/// - Failures before the head are thrown by the call; failures after the head terminate the body with
///   that error.
/// - Cancellation: when the calling task is cancelled before the head, the call must throw (preferably
///   `CancellationError`) and release the network task. After the head, cancelling the task that
///   iterates the body (or dropping its iterator) must cancel the network task.
public protocol NetworkStreamingService: Sendable {
    /// Starts the request and returns as soon as the response head is available.
    ///
    /// - Parameter request: The `URLRequest` to be performed.
    /// - Returns: The streamed response.
    func stream(request: URLRequest) async throws -> StreamResponse
}
