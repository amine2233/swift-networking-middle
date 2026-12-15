import Foundation

/// Errors specific to streamed requests.
public enum NetworkStreamError: Error, Sendable, Equatable {
    /// The provider was created without a ``NetworkStreamingService``.
    ///
    /// Create the provider with `NetworkProviderFactory.createStreaming(...)` to be able to stream.
    case streamingNotConfigured

    /// The transport did not return an HTTP response.
    case invalidResponse

    /// The server answered with a status code outside of the accepted range.
    ///
    /// The body is **not** streamed in this case: it is read (up to
    /// ``NetworkClientConfiguration/Streaming/errorBodyLimit`` bytes) and attached to the error.
    ///
    /// - Parameters:
    ///   - statusCode: The HTTP status code.
    ///   - body: The (possibly truncated) body sent by the server.
    case unacceptableStatusCode(Int, body: Data)
}

extension NetworkStreamError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .streamingNotConfigured:
            "The network provider has no streaming service configured"
        case .invalidResponse:
            "The streamed response is not an HTTP response"
        case let .unacceptableStatusCode(statusCode, body):
            "Unacceptable status code \(statusCode) (\(body.count) bytes of body)"
        }
    }
}
