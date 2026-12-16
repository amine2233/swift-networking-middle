// Apple platforms only: `Network` does not exist on Linux, so this whole file compiles out there.
// It lives in the core module (rather than a separate target) because `Network` is a system
// framework that adds no dependency, and apps get a ready-to-use implementation of
// `NetworkConnectivityMonitoring` without linking an extra product.
#if canImport(Network)
import Foundation
import Network

/// A ``NetworkConnectivityMonitoring`` backed by `NWPathMonitor`.
///
/// The monitor starts when created and stops when deallocated, which also finishes every
/// ``statusUpdates`` stream. Keep a strong reference for as long as you need updates.
///
/// ```swift
/// let monitor = NWPathConnectivityMonitor()
/// for await status in monitor.statusUpdates {
///     print(status.reachability)
/// }
/// ```
///
/// - Note: `NWPathMonitor` reports its first path asynchronously. Until then ``currentStatus`` is
///   `.unsatisfied`; observe ``statusUpdates`` to get the first real value.
public final class NWPathConnectivityMonitor: NetworkConnectivityMonitoring, @unchecked Sendable {
    private let monitor: NWPathMonitor
    private let queue = DispatchQueue(label: "NetworkingMiddle.NWPathConnectivityMonitor")
    private let broadcaster: ConnectivityStatusBroadcaster

    /// Creates and starts a monitor.
    ///
    /// - Parameter requiredInterfaceType: Restricts monitoring to one interface type (e.g. `.wifi`).
    ///   Monitors every interface when nil.
    public init(requiredInterfaceType: NWInterface.InterfaceType? = nil) {
        let monitor: NWPathMonitor
        if let requiredInterfaceType {
            monitor = NWPathMonitor(requiredInterfaceType: requiredInterfaceType)
        } else {
            monitor = NWPathMonitor()
        }
        let broadcaster = ConnectivityStatusBroadcaster(initial: .unsatisfied)

        monitor.pathUpdateHandler = { [weak broadcaster] path in
            broadcaster?.send(NetworkConnectivityStatus(path: path))
        }

        self.monitor = monitor
        self.broadcaster = broadcaster
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
        broadcaster.finish()
    }

    public var currentStatus: NetworkConnectivityStatus {
        broadcaster.currentStatus
    }

    public var statusUpdates: AsyncStream<NetworkConnectivityStatus> {
        broadcaster.subscribe()
    }
}

extension NetworkConnectivityStatus {
    /// Maps an `NWPath` to a status.
    init(path: NWPath) {
        let reachability: Reachability
        switch path.status {
        case .satisfied:
            reachability = .satisfied
        case .requiresConnection:
            reachability = .requiresConnection
        case .unsatisfied:
            reachability = .unsatisfied
        @unknown default:
            reachability = .unsatisfied
        }
        self.init(
            reachability,
            isExpensive: path.isExpensive,
            isConstrained: path.isConstrained
        )
    }
}
#endif
