import Foundation

/// A ``NetworkProvider`` that can also stream response bodies.
///
/// It is a separate protocol on purpose: existing `NetworkProvider` conformers are unaffected, and a
/// provider that can stream is visible in the type system.
///
/// The chainable methods are redeclared with a `StreamingNetworkProvider` return type so that
/// `provider.modifyRequests { … }.stream(baseURL:request:)` keeps compiling without a cast.
public protocol StreamingNetworkProvider: NetworkProvider {
    /// Adds a request modification action. It applies to regular **and** streamed requests.
    func modifyRequests(
        action: @escaping @Sendable (String, inout Request) throws -> Void
    ) -> StreamingNetworkProvider

    /// Adds an interceptor for regular requests. It does **not** apply to streamed requests, use
    /// ``interceptStream(action:)`` for those.
    @discardableResult
    func intercept(
        action: @escaping @Sendable (String, Request, (String, Request) async throws -> Response) async throws
            -> Response
    ) -> StreamingNetworkProvider

    /// Adds an interceptor for streamed requests. See ``StreamInterceptor``.
    @discardableResult
    func interceptStream(
        action: @escaping @Sendable (
            String,
            Request,
            (String, Request) async throws -> StreamResponse
        ) async throws -> StreamResponse
    ) -> StreamingNetworkProvider

    /// Sends a request and returns once the response head has been received and validated; the body
    /// is then delivered progressively.
    ///
    /// Order of operations: modifiers → stream interceptors → transport → status code validation.
    ///
    /// - Parameters:
    ///   - baseURL: The base URL of the request.
    ///   - request: The `Request` to send.
    /// - Returns: The streamed response, with a status code accepted by the configuration.
    /// - Throws: ``NetworkStreamError/unacceptableStatusCode(_:body:)`` when the status is rejected,
    ///   or any transport error.
    func stream(baseURL: String, request: Request) async throws -> StreamResponse
}

extension NetworkProviderFactory {
    /// Creates a `StreamingNetworkProvider`.
    ///
    /// - Parameters:
    ///   - networkService: The service used by `request(baseURL:request:)`.
    ///   - streamingService: The service used by `stream(baseURL:request:)`.
    ///   - modifiers: Request modifiers, applied to regular and streamed requests.
    ///   - interceptors: Interceptors for regular requests only.
    ///   - streamInterceptors: Interceptors for streamed requests only.
    ///   - configuration: The client configuration.
    public static func createStreaming(
        networkService: NetworkService,
        streamingService: NetworkStreamingService,
        modifiers: [RequestModifier] = [],
        interceptors: [Interceptor] = [],
        streamInterceptors: [StreamInterceptor] = [],
        configuration: NetworkClientConfiguration = NetworkClientConfiguration()
    ) -> StreamingNetworkProvider {
        NetworkClientDefault(
            http: networkService,
            streamingService: streamingService,
            modifiers: modifiers,
            interceptors: interceptors,
            streamInterceptors: streamInterceptors,
            configuration: configuration
        )
    }
}
