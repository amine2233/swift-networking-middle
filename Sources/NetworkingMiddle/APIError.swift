import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum APIError: Error, LocalizedError {
    case parser(Error)
    case requestParameters(Error)
    case body(Error)
    case client(String)
    case createQueryParameter(String)
    case response(String)
    case apiError(String?, statusCode: Int?)
    case unknown
    case unauthorized
    case unauthenticated
    case statusCode
    case certificatePinningFailed(String)
    /// The server answered with an HTTP status code outside of the accepted range.
    ///
    /// Carries the status code and the raw body so callers can inspect or decode the server error payload
    /// (see ``Response/decodeError(_:using:)``).
    case httpStatus(statusCode: Int, body: Data?)

    public var errorDescription: String? {
        switch self {
        case let .parser(error):
            "Unable to parse the response: \(error.localizedDescription)"
        case let .requestParameters(error):
            "Invalid request parameters: \(error.localizedDescription)"
        case let .body(error):
            "Invalid request body: \(error.localizedDescription)"
        case let .client(message), let .createQueryParameter(message), let .response(message):
            message
        case let .apiError(message, statusCode):
            [message, statusCode.map { "(status code \($0))" }].compactMap { $0 }.joined(separator: " ")
        case .unknown:
            "Unknown error"
        case .unauthorized:
            "Unauthorized (403)"
        case .unauthenticated:
            "Unauthenticated (401)"
        case .statusCode:
            "Unexpected HTTP status code"
        case let .certificatePinningFailed(host):
            "Certificate pinning failed: \(host)"
        case let .httpStatus(statusCode, body):
            "Unexpected HTTP status code \(statusCode)" + (body.map { " (body: \($0.count) bytes)" } ?? "")
        }
    }

    /// The HTTP status code carried by the error, when there is one.
    public var httpStatusCode: Int? {
        switch self {
        case let .httpStatus(statusCode, _): statusCode
        case let .apiError(_, statusCode): statusCode
        case .unauthenticated: 401
        case .unauthorized: 403
        default: nil
        }
    }

    /// The raw response body carried by the error, when there is one.
    public var responseBody: Data? {
        guard case let .httpStatus(_, body) = self else { return nil }
        return body
    }
}
