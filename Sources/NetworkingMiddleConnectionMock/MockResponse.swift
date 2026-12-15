import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A canned answer returned by `MockNetworkService`.
///
/// A response is either an HTTP response (status code, headers, body) or a transport failure
/// (when `error` is set). The static factories cover the common cases.
public struct MockResponse: @unchecked Sendable {
    /// The HTTP status code. Ignored when `error` is set.
    public var statusCode: Int
    /// Additional response headers. `Content-Type` and `Content-Length` are added by the factories and,
    /// for `Content-Length`, when the body is present and no value was provided.
    public var headers: [String: String]
    /// The response body.
    public var body: Data?
    /// Artificial latency applied before the response is delivered, in seconds. Defaults to zero.
    public var delay: TimeInterval
    /// When set, the completion handler receives this error and no URL response.
    public var error: (any Error)?

    public init(
        statusCode: Int = 200,
        headers: [String: String] = [:],
        body: Data? = nil,
        delay: TimeInterval = 0,
        error: (any Error)? = nil
    ) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
        self.delay = delay
        self.error = error
    }

    /// A JSON response. The string is sent verbatim, which makes it possible to stub malformed JSON.
    public static func json(
        _ json: String,
        statusCode: Int = 200,
        headers: [String: String] = [:],
        delay: TimeInterval = 0
    ) -> MockResponse {
        MockResponse(
            statusCode: statusCode,
            headers: merging(["Content-Type": "application/json"], into: headers),
            body: Data(json.utf8),
            delay: delay
        )
    }

    /// A JSON response encoded from an `Encodable` value.
    public static func json<T: Encodable>(
        _ value: T,
        statusCode: Int = 200,
        headers: [String: String] = [:],
        delay: TimeInterval = 0
    ) throws -> MockResponse {
        let body = try JSONEncoder().encode(value)
        return MockResponse(
            statusCode: statusCode,
            headers: merging(["Content-Type": "application/json"], into: headers),
            body: body,
            delay: delay
        )
    }

    /// A plain text response.
    public static func text(
        _ text: String,
        statusCode: Int = 200,
        headers: [String: String] = [:],
        delay: TimeInterval = 0
    ) -> MockResponse {
        MockResponse(
            statusCode: statusCode,
            headers: merging(["Content-Type": "text/plain; charset=utf-8"], into: headers),
            body: Data(text.utf8),
            delay: delay
        )
    }

    /// A response with a raw body and no implicit `Content-Type`.
    public static func data(
        _ data: Data,
        statusCode: Int = 200,
        headers: [String: String] = [:],
        delay: TimeInterval = 0
    ) -> MockResponse {
        MockResponse(statusCode: statusCode, headers: headers, body: data, delay: delay)
    }

    /// An empty response. Defaults to `204 No Content`.
    public static func empty(
        statusCode: Int = 204,
        headers: [String: String] = [:],
        delay: TimeInterval = 0
    ) -> MockResponse {
        MockResponse(statusCode: statusCode, headers: headers, delay: delay)
    }

    /// A transport failure, as if the connection could not be established or was interrupted.
    public static func failure(_ error: any Error, delay: TimeInterval = 0) -> MockResponse {
        MockResponse(delay: delay, error: error)
    }

    private static func merging(
        _ defaults: [String: String],
        into headers: [String: String]
    ) -> [String: String] {
        var result = headers
        for (name, value) in defaults where !result.keys.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            result[name] = value
        }
        return result
    }
}
