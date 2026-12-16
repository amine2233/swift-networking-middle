import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import NetworkingMiddle
@testable import NetworkingMiddleConnectionMock

final class MockConnectivityMonitorTests: XCTestCase {
    // MARK: - Helpers

    /// Reads `count` values from a stream, or fewer if it finishes or the timeout expires.
    private func collect(
        _ stream: AsyncStream<NetworkConnectivityStatus>,
        count: Int,
        timeout: TimeInterval = 2
    ) async -> [NetworkConnectivityStatus] {
        await withTaskGroup(of: [NetworkConnectivityStatus]?.self) { group in
            group.addTask {
                var values: [NetworkConnectivityStatus] = []
                for await status in stream {
                    values.append(status)
                    if values.count == count { break }
                }
                return values
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? []
        }
    }

    /// True when the stream finishes before the timeout.
    private func finishes(
        _ stream: AsyncStream<NetworkConnectivityStatus>,
        timeout: TimeInterval = 2
    ) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await _ in stream {}
                return true
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return false
            }
            let result = await group.next() ?? false
            group.cancelAll()
            return result
        }
    }

    private func waitUntil(timeout: TimeInterval = 2, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return condition()
    }

    // MARK: - Status model

    func testStatusFactories() {
        XCTAssertEqual(NetworkConnectivityStatus.satisfied.reachability, .satisfied)
        XCTAssertEqual(NetworkConnectivityStatus.unsatisfied.reachability, .unsatisfied)
        XCTAssertEqual(NetworkConnectivityStatus.requiresConnection.reachability, .requiresConnection)
        XCTAssertTrue(NetworkConnectivityStatus.satisfied.isSatisfied)
        XCTAssertFalse(NetworkConnectivityStatus.unsatisfied.isSatisfied)
        XCTAssertFalse(NetworkConnectivityStatus.requiresConnection.isSatisfied)
    }

    func testStatusCarriesExpensiveAndConstrainedFlags() {
        let cellular = NetworkConnectivityStatus(.satisfied, isExpensive: true, isConstrained: true)
        XCTAssertTrue(cellular.isExpensive)
        XCTAssertTrue(cellular.isConstrained)
        XCTAssertNotEqual(cellular, .satisfied)
        XCTAssertFalse(NetworkConnectivityStatus.satisfied.isExpensive)
        XCTAssertFalse(NetworkConnectivityStatus.satisfied.isConstrained)
    }

    // MARK: - Monitor

    func testInitialStatusDefaultsToSatisfied() {
        XCTAssertEqual(MockConnectivityMonitor().currentStatus, .satisfied)
        XCTAssertEqual(MockConnectivityMonitor(initialStatus: .unsatisfied).currentStatus, .unsatisfied)
    }

    func testGoOfflineAndGoOnlineUpdateCurrentStatus() {
        let monitor = MockConnectivityMonitor()
        monitor.goOffline()
        XCTAssertEqual(monitor.currentStatus, .unsatisfied)
        monitor.goOnline()
        XCTAssertEqual(monitor.currentStatus, .satisfied)
        monitor.send(.init(.requiresConnection, isExpensive: true))
        XCTAssertEqual(monitor.currentStatus, .init(.requiresConnection, isExpensive: true))
    }

    func testStreamStartsWithCurrentStatusThenYieldsChanges() async {
        let monitor = MockConnectivityMonitor()
        let stream = monitor.statusUpdates

        monitor.goOffline()
        monitor.goOnline()
        monitor.send(.init(.satisfied, isExpensive: true))

        let values = await collect(stream, count: 4)
        XCTAssertEqual(values, [.satisfied, .unsatisfied, .satisfied, .init(.satisfied, isExpensive: true)])
    }

    func testLateSubscriberReceivesTheCurrentStatusFirst() async {
        let monitor = MockConnectivityMonitor()
        monitor.goOffline()

        let values = await collect(monitor.statusUpdates, count: 1)
        XCTAssertEqual(values, [.unsatisfied])
    }

    func testMultipleSubscribersEachReceiveEveryUpdate() async {
        let monitor = MockConnectivityMonitor()
        let streams = (0..<5).map { _ in monitor.statusUpdates }
        XCTAssertEqual(monitor.subscriberCount, 5)

        monitor.goOffline()
        monitor.goOnline()

        for stream in streams {
            let values = await collect(stream, count: 3)
            XCTAssertEqual(values, [.satisfied, .unsatisfied, .satisfied])
        }
    }

    func testSubscribersAreIndependent() async {
        let monitor = MockConnectivityMonitor()
        let early = monitor.statusUpdates
        monitor.goOffline()
        let late = monitor.statusUpdates
        monitor.goOnline()

        let earlyValues = await collect(early, count: 3)
        let lateValues = await collect(late, count: 2)
        XCTAssertEqual(earlyValues, [.satisfied, .unsatisfied, .satisfied])
        XCTAssertEqual(lateValues, [.unsatisfied, .satisfied])
    }

    func testStreamFinishesWhenTheMonitorIsDeallocated() async {
        var monitor: MockConnectivityMonitor? = MockConnectivityMonitor()
        let stream = monitor!.statusUpdates
        let other = monitor!.statusUpdates

        monitor = nil

        let firstFinished = await finishes(stream)
        let secondFinished = await finishes(other)
        XCTAssertTrue(firstFinished)
        XCTAssertTrue(secondFinished)
    }

    func testStreamFinishesWhenTheMonitorIsFinished() async {
        let monitor = MockConnectivityMonitor()
        let stream = monitor.statusUpdates

        monitor.goOffline()
        monitor.finish()
        monitor.goOnline() // ignored: the monitor is finished

        let values = await collect(stream, count: 10)
        XCTAssertEqual(values, [.satisfied, .unsatisfied])
        XCTAssertEqual(monitor.currentStatus, .unsatisfied)
        XCTAssertEqual(monitor.subscriberCount, 0)

        let afterFinish = await collect(monitor.statusUpdates, count: 10)
        XCTAssertEqual(afterFinish, [.unsatisfied])
    }

    func testCancellingTheConsumerUnsubscribes() async {
        let monitor = MockConnectivityMonitor()
        let stream = monitor.statusUpdates

        let consumer = Task {
            for await _ in stream {}
        }
        let subscribed = await waitUntil { monitor.subscriberCount == 1 }
        XCTAssertTrue(subscribed)

        consumer.cancel()
        _ = await consumer.value

        let unsubscribed = await waitUntil { monitor.subscriberCount == 0 }
        XCTAssertTrue(unsubscribed)
    }

    func testDroppingTheStreamUnsubscribes() async {
        let monitor = MockConnectivityMonitor()
        do {
            let stream = monitor.statusUpdates
            var iterator = stream.makeAsyncIterator()
            _ = await iterator.next()
            XCTAssertEqual(monitor.subscriberCount, 1)
        }
        let unsubscribed = await waitUntil { monitor.subscriberCount == 0 }
        XCTAssertTrue(unsubscribed)
    }

    func testConcurrentSendsAreAllDelivered() async {
        let monitor = MockConnectivityMonitor()
        let stream = monitor.statusUpdates

        await withTaskGroup(of: Void.self) { group in
            for index in 0..<20 {
                group.addTask {
                    monitor.send(index.isMultiple(of: 2) ? .satisfied : .unsatisfied)
                }
            }
        }

        // The initial value plus the 20 updates (the buffer keeps the 32 newest).
        let values = await collect(stream, count: 21)
        XCTAssertEqual(values.count, 21)
        XCTAssertEqual(values.first, .satisfied)
    }

    // MARK: - Linkage with MockNetworkService

    private func linkedProvider(
        _ service: MockNetworkService
    ) -> NetworkProvider {
        NetworkProviderFactory.create(networkService: service)
    }

    func testRequestsSucceedWhileTheLinkedMonitorIsSatisfied() async {
        let monitor = MockConnectivityMonitor()
        let service = MockNetworkService(connectivity: monitor)
        service.stub(.get("/ping"), .json("{}"))

        let result = await requestOutcome(linkedProvider(service))
        XCTAssertEqual(result.code, 200)
    }

    func testRequestsFailWhileTheLinkedMonitorIsUnsatisfied() async {
        let monitor = MockConnectivityMonitor(initialStatus: .unsatisfied)
        let service = MockNetworkService(connectivity: monitor)
        service.stub(.get("/ping"), .json("{}"))

        let result = await requestOutcome(linkedProvider(service))
        XCTAssertEqual(result.error, .notConnectedToInternet)
        XCTAssertEqual(service.requestCount, 1)
    }

    func testOfflineToOnlineScenarioThroughTheMonitor() async {
        let monitor = MockConnectivityMonitor()
        let service = MockNetworkService(connectivity: monitor)
        service.stub(.get("/ping"), .json("{}"))
        let provider = linkedProvider(service)

        let before = await requestOutcome(provider)
        monitor.goOffline()
        let during = await requestOutcome(provider)
        monitor.goOnline()
        let after = await requestOutcome(provider)

        XCTAssertEqual(before.code, 200)
        XCTAssertEqual(during.error, .notConnectedToInternet)
        XCTAssertEqual(after.code, 200)
    }

    func testRequiresConnectionDoesNotFailRequests() async {
        let monitor = MockConnectivityMonitor(initialStatus: .requiresConnection)
        let service = MockNetworkService(connectivity: monitor)
        service.stub(.get("/ping"), .json("{}"))

        let result = await requestOutcome(linkedProvider(service))
        XCTAssertEqual(result.code, 200)
    }

    func testConnectivityCanBeLinkedAndUnlinkedAtRuntime() async {
        let monitor = MockConnectivityMonitor(initialStatus: .unsatisfied)
        let service = MockNetworkService()
        service.stub(.get("/ping"), .json("{}"))
        let provider = linkedProvider(service)

        let unlinked = await requestOutcome(provider)
        XCTAssertEqual(unlinked.code, 200)

        service.connectivity = monitor
        let linked = await requestOutcome(provider)
        XCTAssertEqual(linked.error, .notConnectedToInternet)

        service.connectivity = nil
        let unlinkedAgain = await requestOutcome(provider)
        XCTAssertEqual(unlinkedAgain.code, 200)
    }

    func testLinkedMonitorTakesPrecedenceOverTheCondition() async {
        let monitor = MockConnectivityMonitor(initialStatus: .unsatisfied)
        let service = MockNetworkService(connectivity: monitor)
        service.stub(.get("/ping"), .json("{}"))
        service.condition = .flaky(failures: 1, error: .timedOut)

        let offline = await requestOutcome(linkedProvider(service))
        XCTAssertEqual(offline.error, .notConnectedToInternet)
        // The flaky failure was not consumed while the monitor was unsatisfied.
        XCTAssertEqual(service.condition, .flaky(failures: 1, error: .timedOut))

        monitor.goOnline()
        let flaky = await requestOutcome(linkedProvider(service))
        XCTAssertEqual(flaky.error, .timedOut)
    }

    func testManyParallelRequestsWhileTheMonitorToggles() async {
        let monitor = MockConnectivityMonitor()
        let service = MockNetworkService(connectivity: monitor)
        service.stub(.get("/ping"), .json("{}"))
        let provider = linkedProvider(service)
        let total = 300

        let outcomes = await withTaskGroup(of: URLError.Code?.self) { group in
            for index in 0..<total {
                group.addTask {
                    if index % 7 == 0 {
                        index % 2 == 0 ? monitor.goOffline() : monitor.goOnline()
                    }
                    return await requestOutcome(provider).error
                }
            }
            var codes: [URLError.Code?] = []
            for await code in group {
                codes.append(code)
            }
            return codes
        }

        XCTAssertEqual(outcomes.count, total)
        XCTAssertEqual(service.requestCount, total)
        XCTAssertTrue(outcomes.allSatisfy { $0 == .none || $0 == .some(.notConnectedToInternet) })
    }
}

private func requestOutcome(_ provider: NetworkProvider) async -> (code: Int?, error: URLError.Code?) {
    do {
        let response = try await provider.request(
            baseURL: "https://api.example.com",
            request: RequestFactory.create(path: "/ping", method: .get)
        )
        return (response.statusCode, (response.error as? URLError)?.code)
    } catch {
        return (nil, (error as? URLError)?.code)
    }
}
