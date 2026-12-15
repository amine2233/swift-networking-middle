import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import AnyCodable

/// A streamed HTTP response: the response *head* (status code and headers) is available as soon as it
/// has been received, the body is delivered progressively through ``body``.
///
/// ``body`` is a single-consumer `AsyncThrowingStream`. Cancelling the task that iterates it (or
/// dropping the iterator) cancels the underlying network task.
public struct StreamResponse: Sendable {
    /// The request that produced this response.
    public let request: URLRequest
    /// The HTTP status code.
    public let statusCode: Int
    /// The HTTP response headers.
    public let headers: [AnyHashable: AnyCodable]
    /// The body, delivered as network chunks.
    ///
    /// Chunk boundaries are arbitrary: they do not match lines, events or JSON documents. Use
    /// ``lines(omittingEmptyLines:)``, ``serverSentEvents()`` or ``jsonLines(of:decoder:)`` to get
    /// meaningful units.
    public let body: AsyncThrowingStream<Data, Error>

    /// Creates a streamed response.
    public init(
        request: URLRequest,
        statusCode: Int,
        headers: [AnyHashable: AnyCodable] = [:],
        body: AsyncThrowingStream<Data, Error>
    ) {
        self.request = request
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }

    /// Creates a streamed response from plain `String` headers.
    ///
    /// This is the initializer to use when implementing ``NetworkStreamingService`` outside of this
    /// package: it does not require to import `AnyCodable`.
    public init(
        request: URLRequest,
        statusCode: Int,
        headers: [String: String],
        body: AsyncThrowingStream<Data, Error>
    ) {
        self.init(
            request: request,
            statusCode: statusCode,
            headers: headers.reduce(into: [AnyHashable: AnyCodable]()) { $0[$1.key] = AnyCodable($1.value) },
            body: body
        )
    }

    /// `true` when ``statusCode`` is in `200..<300`.
    public var isSuccessful: Bool {
        (200 ..< 300).contains(statusCode)
    }

    /// Returns the value of a header, matching the field name case-insensitively.
    public func value(forHTTPHeaderField field: String) -> String? {
        let field = field.lowercased()
        for (key, value) in headers {
            guard let name = key.base as? String, name.lowercased() == field else { continue }
            return value.value as? String ?? "\(value.value)"
        }
        return nil
    }

    /// Returns a copy of the response with another body.
    ///
    /// Typically used by a ``StreamInterceptor`` to observe or transform the chunks.
    public func replacingBody(with body: AsyncThrowingStream<Data, Error>) -> StreamResponse {
        StreamResponse(request: request, statusCode: statusCode, headers: headers, body: body)
    }
}
