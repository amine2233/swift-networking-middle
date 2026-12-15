import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Describes when and how long to wait before a failed request is retried.
///
/// The default policy retries up to 3 times, with exponential backoff (0.5s, 1s, 2s…, capped at 30s) and
/// ±20% jitter, on transient failures only:
/// - HTTP `408`, `429`, `500`, `502`, `503`, `504`
/// - transient transport errors (`URLError` timed out, connection lost, cannot connect, DNS lookup failed)
///
/// Only idempotent methods (`GET`, `HEAD`, `PUT`, `DELETE`, `OPTIONS`) are retried by default, so a `POST`
/// is never replayed unless you opt in through ``retryableMethods``.
/// A `Retry-After` response header (seconds or HTTP date) takes precedence over the computed delay.
public struct RetryPolicy: Sendable {
    /// The maximum number of retries (the request is sent at most `maxRetries + 1` times).
    public var maxRetries: Int
    /// The delay before the first retry, in seconds.
    public var initialDelay: TimeInterval
    /// The factor applied to the delay after each retry.
    public var multiplier: Double
    /// The upper bound of any delay (including `Retry-After`), in seconds.
    public var maxDelay: TimeInterval
    /// The fraction (`0...1`) of the delay that is randomised, to avoid synchronised retries.
    public var jitter: Double
    /// The HTTP status codes that trigger a retry.
    public var retryableStatusCodes: Set<Int>
    /// The HTTP methods (upper-case raw values) that may be retried.
    public var retryableMethods: Set<String>
    /// Whether the `Retry-After` header is honoured.
    public var respectsRetryAfter: Bool

    public init(
        maxRetries: Int = 3,
        initialDelay: TimeInterval = 0.5,
        multiplier: Double = 2,
        maxDelay: TimeInterval = 30,
        jitter: Double = 0.2,
        retryableStatusCodes: Set<Int> = [408, 429, 500, 502, 503, 504],
        retryableMethods: Set<String> = ["GET", "HEAD", "PUT", "DELETE", "OPTIONS"],
        respectsRetryAfter: Bool = true
    ) {
        self.maxRetries = max(0, maxRetries)
        self.initialDelay = max(0, initialDelay)
        self.multiplier = max(1, multiplier)
        self.maxDelay = max(0, maxDelay)
        self.jitter = min(1, max(0, jitter))
        self.retryableStatusCodes = retryableStatusCodes
        self.retryableMethods = retryableMethods
        self.respectsRetryAfter = respectsRetryAfter
    }

    /// The default policy.
    public static let `default` = RetryPolicy()

    /// The backoff delay before the retry number `retry` (0 for the first retry).
    ///
    /// - Parameters:
    ///   - retry: The zero-based retry index.
    ///   - jitterSample: A value in `0..<1` used to randomise the delay. Injectable for tests.
    public func delay(forRetry retry: Int, jitterSample: Double = .random(in: 0..<1)) -> TimeInterval {
        let base = min(maxDelay, initialDelay * pow(multiplier, Double(max(0, retry))))
        // Spread the delay over [base * (1 - jitter), base].
        return base * (1 - jitter * jitterSample)
    }

    /// Whether the given error is a transient transport failure worth retrying.
    public func isRetryable(error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .timedOut, .networkConnectionLost, .cannotConnectToHost, .dnsLookupFailed:
            return true
        default:
            return false
        }
    }

    /// Whether the response should be retried.
    public func isRetryable(response: Response) -> Bool {
        if let error = response.error { return isRetryable(error: error) }
        return retryableStatusCodes.contains(response.statusCode)
    }

    /// The delay requested by the server through `Retry-After`, in seconds.
    func retryAfter(response: Response, now: Date = Date()) -> TimeInterval? {
        guard respectsRetryAfter else { return nil }
        guard
            let value = response.headers.first(where: {
                ($0.key.base as? String)?.lowercased() == "retry-after"
            })?.value.value as? String
        else { return nil }

        let trimmed = value.trimmingCharacters(in: .whitespaces)
        if let seconds = TimeInterval(trimmed) { return max(0, seconds) }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: trimmed).map { max(0, $0.timeIntervalSince(now)) }
    }
}

/// An ``Interceptor`` that retries transient failures with exponential backoff.
///
/// Place it *last* in the interceptor list to retry the raw network call, or first to wrap other
/// interceptors (e.g. a logger placed after it logs every attempt). Cancelling the surrounding task
/// stops the retries immediately.
struct RetryInterceptor: Interceptor {
    typealias Sleep = @Sendable (TimeInterval) async throws -> Void

    let policy: RetryPolicy
    let sleep: Sleep

    init(policy: RetryPolicy, sleep: @escaping Sleep) {
        self.policy = policy
        self.sleep = sleep
    }

    func intercept(
        baseURL: String,
        request: any Request,
        next: Interceptor.Next
    ) async throws -> any Response {
        guard policy.retryableMethods.contains(request.method.rawValue.uppercased()) else {
            return try await next(baseURL, request)
        }

        var retry = 0
        while true {
            try Task.checkCancellation()

            let outcome: Result<any Response, Error>
            do {
                outcome = .success(try await next(baseURL, request))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                outcome = .failure(error)
            }

            let delay: TimeInterval
            switch outcome {
            case let .success(response):
                guard retry < policy.maxRetries, policy.isRetryable(response: response) else {
                    return response
                }
                delay = min(
                    policy.maxDelay,
                    policy.retryAfter(response: response) ?? policy.delay(forRetry: retry)
                )
            case let .failure(error):
                guard retry < policy.maxRetries, policy.isRetryable(error: error) else {
                    throw error
                }
                delay = policy.delay(forRetry: retry)
            }

            try await sleep(delay)
            retry += 1
        }
    }
}

extension InterceptorFactory {
    /// Create an interceptor that retries transient failures with exponential backoff.
    ///
    /// ```swift
    /// let provider = NetworkProviderFactory.create(
    ///     networkService: URLSession.shared,
    ///     interceptors: [InterceptorFactory.retry(policy: .init(maxRetries: 2))]
    /// )
    /// ```
    ///
    /// - Parameters:
    ///   - policy: When and how long to wait between attempts.
    ///   - sleep: Suspends for the given number of seconds; throws when cancelled. Defaults to
    ///     `Task.sleep`, override it to avoid real waiting in tests.
    /// - Returns: A new `Interceptor`
    public static func retry(
        policy: RetryPolicy = .default,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
        }
    ) -> any Interceptor {
        RetryInterceptor(policy: policy, sleep: sleep)
    }
}
