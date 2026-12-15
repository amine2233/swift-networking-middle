import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The simulated state of the connection, applied by `MockNetworkService` before any stub.
///
/// Change it at any time with `service.condition = .offline`. Requests already created keep the
/// outcome they were given when they were created.
public enum MockConnectionCondition: Sendable, Hashable {
    /// Requests reach the stubs normally. This is the default.
    case online
    /// Requests fail with `URLError.notConnectedToInternet`.
    case offline
    /// Requests fail with `URLError.timedOut`.
    case timeout
    /// Requests fail with `URLError.networkConnectionLost`.
    case connectionLost
    /// Requests fail with `URLError.cannotFindHost`.
    case dnsFailure
    /// Requests reach the stubs, with this additional latency (in seconds) added to their own delay.
    case latency(TimeInterval)
    /// The next `failures` requests fail with `error`, then the condition becomes `.online`.
    ///
    /// Useful to test retry logic: a flaky connection that recovers.
    case flaky(failures: Int, error: URLError.Code = .networkConnectionLost)

    /// The transport error this condition produces, when it fails requests unconditionally.
    var failureCode: URLError.Code? {
        switch self {
        case .offline: .notConnectedToInternet
        case .timeout: .timedOut
        case .connectionLost: .networkConnectionLost
        case .dnsFailure: .cannotFindHost
        case .online, .latency, .flaky: nil
        }
    }
}
