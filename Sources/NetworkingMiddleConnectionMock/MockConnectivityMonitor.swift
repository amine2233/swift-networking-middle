import Foundation
import NetworkingMiddle

/// A ``NetworkConnectivityMonitoring`` test double that tests drive by hand.
///
/// ```swift
/// let monitor = MockConnectivityMonitor()
/// let viewModel = ReachabilityViewModel(monitor: monitor)
///
/// monitor.goOffline()
/// // ... assert the offline banner is shown ...
/// monitor.goOnline()
/// ```
///
/// Pass it to `MockNetworkService(connectivity:)` to make requests fail while it is unsatisfied.
///
/// Every ``statusUpdates`` stream starts with the current status. All streams finish when the
/// monitor is deallocated or ``finish()`` is called.
public final class MockConnectivityMonitor: NetworkConnectivityMonitoring, @unchecked Sendable {
    private let broadcaster: ConnectivityStatusBroadcaster

    /// Creates a monitor.
    ///
    /// - Parameter initialStatus: The status before any change. Defaults to `.satisfied`.
    public init(initialStatus: NetworkConnectivityStatus = .satisfied) {
        broadcaster = ConnectivityStatusBroadcaster(initial: initialStatus)
    }

    public var currentStatus: NetworkConnectivityStatus {
        broadcaster.currentStatus
    }

    public var statusUpdates: AsyncStream<NetworkConnectivityStatus> {
        broadcaster.subscribe()
    }

    /// The number of streams currently subscribed. Useful to assert that cancelled consumers unsubscribe.
    public var subscriberCount: Int {
        broadcaster.subscriberCount
    }

    /// Publishes `.unsatisfied`.
    public func goOffline() {
        send(.unsatisfied)
    }

    /// Publishes `.satisfied`.
    public func goOnline() {
        send(.satisfied)
    }

    /// Publishes any status, e.g. `.init(.satisfied, isExpensive: true)` for a cellular link.
    public func send(_ status: NetworkConnectivityStatus) {
        broadcaster.send(status)
    }

    /// Finishes every stream. The status can no longer change afterwards.
    public func finish() {
        broadcaster.finish()
    }
}
