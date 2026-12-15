import Foundation

/// A snapshot of the device connectivity, independent of any platform framework.
///
/// It mirrors the information exposed by `NWPath` (satisfied / unsatisfied / requires connection,
/// expensive and constrained links) without importing `Network`, so code that reacts to connectivity
/// can be written, and tested, on every platform.
public struct NetworkConnectivityStatus: Sendable, Hashable {
    /// Whether the network can currently be used.
    public enum Reachability: Sendable, Hashable {
        /// A usable network path exists.
        case satisfied
        /// No usable network path exists.
        case unsatisfied
        /// A network path exists but a connection must be established first (e.g. VPN on demand).
        case requiresConnection
    }

    /// Whether the network can currently be used.
    public var reachability: Reachability
    /// Whether the active path uses a costly interface, such as cellular or a personal hotspot.
    public var isExpensive: Bool
    /// Whether the active path is in Low Data Mode.
    public var isConstrained: Bool

    public init(
        _ reachability: Reachability,
        isExpensive: Bool = false,
        isConstrained: Bool = false
    ) {
        self.reachability = reachability
        self.isExpensive = isExpensive
        self.isConstrained = isConstrained
    }

    /// A usable, inexpensive and unconstrained path.
    public static let satisfied = NetworkConnectivityStatus(.satisfied)
    /// No usable path.
    public static let unsatisfied = NetworkConnectivityStatus(.unsatisfied)
    /// A path that needs a connection to be established first.
    public static let requiresConnection = NetworkConnectivityStatus(.requiresConnection)

    /// True when ``reachability`` is `.satisfied`.
    public var isSatisfied: Bool {
        reachability == .satisfied
    }
}

/// Observes the device connectivity.
///
/// This is the contract that application code depends on. The core module only declares it, so it
/// stays free of platform frameworks:
/// - `NWPathConnectivityMonitor` is the real implementation (Apple platforms, built on `NWPathMonitor`).
/// - `MockConnectivityMonitor` (module `NetworkingMiddleConnectionMock`) is a test double that tests
///   drive by hand.
///
/// ```swift
/// func watch(_ monitor: some NetworkConnectivityMonitoring) async {
///     for await status in monitor.statusUpdates where !status.isSatisfied {
///         showOfflineBanner()
///     }
/// }
/// ```
public protocol NetworkConnectivityMonitoring: Sendable {
    /// The latest known status.
    var currentStatus: NetworkConnectivityStatus { get }

    /// A new stream of status changes.
    ///
    /// Every call returns an independent stream, so several consumers can observe the same monitor.
    /// A stream starts with the current status, then yields each change. It finishes when the monitor
    /// is deallocated or stopped; cancelling the consuming task unsubscribes it.
    var statusUpdates: AsyncStream<NetworkConnectivityStatus> { get }
}

/// Fans a connectivity status out to any number of `AsyncStream` subscribers.
///
/// Shared by the `NWPathMonitor` adapter and the mock monitor so both have identical stream semantics.
package final class ConnectivityStatusBroadcaster: @unchecked Sendable {
    private let lock = NSLock()
    private var status: NetworkConnectivityStatus
    private var continuations: [UUID: AsyncStream<NetworkConnectivityStatus>.Continuation] = [:]
    private var isFinished = false

    package init(initial: NetworkConnectivityStatus) {
        status = initial
    }

    deinit {
        finish()
    }

    package var currentStatus: NetworkConnectivityStatus {
        lock.lock()
        defer { lock.unlock() }
        return status
    }

    package var subscriberCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return continuations.count
    }

    /// A new stream that starts with the current status.
    package func subscribe() -> AsyncStream<NetworkConnectivityStatus> {
        AsyncStream(bufferingPolicy: .bufferingNewest(32)) { continuation in
            lock.lock()
            defer { lock.unlock() }

            continuation.yield(status)
            guard !isFinished else {
                continuation.finish()
                return
            }

            let id = UUID()
            continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                self?.removeContinuation(id)
            }
        }
    }

    /// Stores the status and delivers it to every subscriber.
    package func send(_ newStatus: NetworkConnectivityStatus) {
        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return
        }
        status = newStatus
        let targets = Array(continuations.values)
        lock.unlock()

        for continuation in targets {
            continuation.yield(newStatus)
        }
    }

    /// Finishes every stream. Streams created afterwards yield the last status, then finish.
    package func finish() {
        lock.lock()
        isFinished = true
        let targets = Array(continuations.values)
        continuations.removeAll()
        lock.unlock()

        for continuation in targets {
            continuation.finish()
        }
    }

    private func removeContinuation(_ id: UUID) {
        lock.lock()
        continuations[id] = nil
        lock.unlock()
    }
}
