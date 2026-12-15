import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import NetworkingMiddle

/// Selects the requests a stub applies to.
///
/// All the configured criteria must match. Criteria left at nil are ignored.
///
/// ```swift
/// mock.stub(.get("/users/1"), MockResponse.json(...))
/// mock.stub(.post("/users").withQuery(["sendEmail": "true"]), ...)
/// mock.stub(.method(.get, path: "/users/*"), ...)   // prefix match
/// mock.stub(MockRequestMatcher { $0.value(forHTTPHeaderField: "X-Test") == "1" }, ...)
/// ```
public struct MockRequestMatcher: Sendable {
    /// The expected HTTP method. nil matches every method.
    public var method: HTTPMethod?
    /// The expected path. A trailing "/\*" (for example "/users/*") matches any path with that prefix.
    /// nil matches every path.
    public var path: String?
    /// Query parameters that must be present. A nil value only requires the key to exist.
    public var query: [String: String?]?
    /// Headers that must be present with the given value. Header names are matched case-insensitively.
    public var headers: [String: String]?
    /// An additional predicate for anything the built-in criteria cannot express.
    public var predicate: (@Sendable (URLRequest) -> Bool)?

    public init(
        method: HTTPMethod? = nil,
        path: String? = nil,
        query: [String: String?]? = nil,
        headers: [String: String]? = nil,
        predicate: (@Sendable (URLRequest) -> Bool)? = nil
    ) {
        self.method = method
        self.path = path
        self.query = query
        self.headers = headers
        self.predicate = predicate
    }

    /// Matches every request.
    public static func any() -> MockRequestMatcher {
        MockRequestMatcher()
    }

    /// Matches GET requests for the given path.
    public static func get(_ path: String) -> MockRequestMatcher {
        MockRequestMatcher(method: .get, path: path)
    }

    /// Matches POST requests for the given path.
    public static func post(_ path: String) -> MockRequestMatcher {
        MockRequestMatcher(method: .post, path: path)
    }

    /// Matches PUT requests for the given path.
    public static func put(_ path: String) -> MockRequestMatcher {
        MockRequestMatcher(method: .put, path: path)
    }

    /// Matches PATCH requests for the given path.
    public static func patch(_ path: String) -> MockRequestMatcher {
        MockRequestMatcher(method: .patch, path: path)
    }

    /// Matches DELETE requests for the given path.
    public static func delete(_ path: String) -> MockRequestMatcher {
        MockRequestMatcher(method: .delete, path: path)
    }

    /// Matches HEAD requests for the given path.
    public static func head(_ path: String) -> MockRequestMatcher {
        MockRequestMatcher(method: .head, path: path)
    }

    /// Matches requests with the given method and path.
    public static func method(_ method: HTTPMethod, path: String) -> MockRequestMatcher {
        MockRequestMatcher(method: method, path: path)
    }

    /// Returns a copy that also requires the given query parameters.
    public func withQuery(_ query: [String: String?]) -> MockRequestMatcher {
        var copy = self
        copy.query = query
        return copy
    }

    /// Returns a copy that also requires the given header.
    public func withHeader(_ name: String, value: String) -> MockRequestMatcher {
        var copy = self
        copy.headers = (copy.headers ?? [:]).merging([name: value]) { _, new in new }
        return copy
    }

    /// Returns a copy that also requires the given headers.
    public func withHeaders(_ headers: [String: String]) -> MockRequestMatcher {
        var copy = self
        copy.headers = (copy.headers ?? [:]).merging(headers) { _, new in new }
        return copy
    }

    /// Returns a copy that also requires the predicate to pass.
    public func matching(_ predicate: @escaping @Sendable (URLRequest) -> Bool) -> MockRequestMatcher {
        var copy = self
        let existing = copy.predicate
        copy.predicate = { request in
            (existing?(request) ?? true) && predicate(request)
        }
        return copy
    }

    /// Whether the request satisfies every configured criterion.
    public func matches(_ request: URLRequest) -> Bool {
        if let method, (request.httpMethod ?? "GET") != method.rawValue {
            return false
        }

        if let path {
            let requestPath = request.url?.path ?? ""
            if path.hasSuffix("/*") {
                let prefix = String(path.dropLast())
                guard requestPath.hasPrefix(prefix) else { return false }
            } else if requestPath != path {
                return false
            }
        }

        if let query {
            let items = request.url.flatMap {
                URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems
            } ?? []
            var values: [String: String] = [:]
            for item in items where values[item.name] == nil {
                values[item.name] = item.value
            }
            for (name, expected) in query {
                guard let actual = values[name] else { return false }
                if let expected, actual != expected { return false }
            }
        }

        if let headers {
            for (name, expected) in headers {
                guard request.value(forHTTPHeaderField: name) == expected else { return false }
            }
        }

        if let predicate, !predicate(request) {
            return false
        }

        return true
    }
}
