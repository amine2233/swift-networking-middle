import Foundation

/// Intercepts the *opening* of a streamed request.
///
/// ``Interceptor`` can not be reused for streams: it returns a ``Response`` whose body is a fully
/// buffered `Data`, which is exactly what streaming avoids. A `StreamInterceptor` is the equivalent
/// contract for ``StreamResponse``.
///
/// ## How it relates to the other pieces
///
/// ```
/// stream(baseURL:request:)
///   → RequestModifiers (shared with request(baseURL:request:))
///   → StreamInterceptors (same nesting as Interceptor: the first added is the outermost)
///   → NetworkStreamingService.stream(request:)
///   → status code validation (inside the chain, so interceptors see rejected statuses as errors)
/// ```
///
/// An interceptor runs once, when the head is received (or when opening fails). It can
/// - observe or alter the request before `next`,
/// - retry / fail based on the head,
/// - wrap the body with ``StreamResponse/replacingBody(with:)`` to observe chunks.
public protocol StreamInterceptor: Sendable {
    /// The next handler in the chain.
    typealias Next = (String, Request) async throws -> StreamResponse

    /// Intercepts the opening of a streamed request.
    ///
    /// - Parameters:
    ///   - baseURL: The base URL of the request.
    ///   - request: The `Request` (already modified by the `RequestModifier`s).
    ///   - next: The next handler to invoke.
    /// - Returns: The streamed response.
    func intercept(baseURL: String, request: Request, next: Next) async throws -> StreamResponse
}

/// A factory for creating stream interceptors.
public enum StreamInterceptorFactory: Sendable {
    /// Logs the request line and the response head (status code) of a streamed request.
    ///
    /// - Parameter printer: The callback receiving the log message.
    public static func logger(
        _ printer: @escaping @Sendable (String) -> Void
    ) -> any StreamInterceptor {
        StreamInterceptorLogger(printer)
    }
}

struct StreamInterceptorLogger: StreamInterceptor {
    private let printer: @Sendable (String) -> Void

    init(_ printer: @escaping @Sendable (String) -> Void) {
        self.printer = printer
    }

    func intercept(
        baseURL: String,
        request: any Request,
        next: (String, any Request) async throws -> StreamResponse
    ) async throws -> StreamResponse {
        let started = Date()
        do {
            let response = try await next(baseURL, request)
            let elapsed = Date().timeIntervalSince(started)
            printer("[Stream][\(request.method.rawValue)] \(baseURL)\(request.path) "
                + "-> \(response.statusCode) (head in \(elapsed)s)")
            return response
        } catch {
            printer("[Stream][\(request.method.rawValue)] \(baseURL)\(request.path) failed: \(error)")
            throw error
        }
    }
}
