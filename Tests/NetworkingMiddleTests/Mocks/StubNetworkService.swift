import Foundation
@testable import NetworkingMiddle
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A scriptable `NetworkService` that never touches the network.
final class StubNetworkService: NetworkService, @unchecked Sendable {
    enum Behaviour: Sendable {
        /// Answers with an `HTTPURLResponse`.
        case http(status: Int, body: Data?, headers: [String: String])
        /// Fails with the given error.
        case failure(any Error)
        /// Answers with a non-HTTP `URLResponse`.
        case nonHTTP
        /// Never answers by itself, only (with `URLError.cancelled`) when the task is cancelled.
        case hangUntilCancelled
    }

    private let lock = NSLock()
    private var _requests: [URLRequest] = []
    private var _cancelled = 0
    private let behaviour: Behaviour

    init(_ behaviour: Behaviour = .http(status: 200, body: nil, headers: [:])) {
        self.behaviour = behaviour
    }

    var requests: [URLRequest] { lock.withLock { _requests } }
    var cancelledTasks: Int { lock.withLock { _cancelled } }

    private final class Task: NetworkTask, @unchecked Sendable {
        let onResume: @Sendable () -> Void
        let onCancel: @Sendable () -> Void
        init(onResume: @escaping @Sendable () -> Void, onCancel: @escaping @Sendable () -> Void) {
            self.onResume = onResume
            self.onCancel = onCancel
        }

        func resume() { onResume() }
        func cancel() { onCancel() }
    }

    func dataTask(
        request: URLRequest,
        completionHandler: @escaping @Sendable (Data?, URLResponse?, Error?) -> Void
    ) -> NetworkTask {
        lock.withLock { _requests.append(request) }
        let url = request.url ?? URL(string: "https://example.com")!
        switch behaviour {
        case let .http(status, body, headers):
            return Task(
                onResume: {
                    let response = HTTPURLResponse(
                        url: url, statusCode: status, httpVersion: nil, headerFields: headers
                    )
                    completionHandler(body, response, nil)
                },
                onCancel: {}
            )
        case let .failure(error):
            return Task(onResume: { completionHandler(nil, nil, error) }, onCancel: {})
        case .nonHTTP:
            return Task(
                onResume: { completionHandler(Data(), URLResponse(url: url, mimeType: nil, expectedContentLength: 0, textEncodingName: nil), nil) },
                onCancel: {}
            )
        case .hangUntilCancelled:
            return Task(
                onResume: {},
                onCancel: {
                    self.lock.withLock { self._cancelled += 1 }
                    completionHandler(nil, nil, URLError(.cancelled))
                }
            )
        }
    }

    func dataTask(
        url: URL,
        completionHandler: @escaping @Sendable (Data?, URLResponse?, Error?) -> Void
    ) -> NetworkTask {
        dataTask(request: URLRequest(url: url), completionHandler: completionHandler)
    }
}
