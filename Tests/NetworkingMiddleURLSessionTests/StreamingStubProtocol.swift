import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A `URLProtocol` that plays a scripted streamed response, so the adapter is tested through the real
/// `URLSession` + delegate machinery without any network access.
final class StreamingStubProtocol: URLProtocol {
    struct Stub: Sendable {
        var statusCode = 200
        var headers: [String: String] = [:]
        var chunks: [Data] = []
        /// Delay before the head is delivered.
        var headDelay: TimeInterval = 0
        /// Delay between chunks.
        var chunkInterval: TimeInterval = 0
        /// Fail the load instead of delivering a head.
        var failBeforeHead: URLError.Code?
        /// Fail the load after the chunks.
        var failAfterChunks: URLError.Code?
        /// Keep the connection open after the chunks.
        var hold = false
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var stubs: [String: Stub] = [:]
    nonisolated(unsafe) private static var stopped: Set<String> = []

    static func register(_ stub: Stub, path: String) {
        lock.lock()
        defer { lock.unlock() }
        stubs[path] = stub
        stopped.remove(path)
    }

    static func didStopLoading(path: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped.contains(path)
    }

    private static func stub(for path: String) -> Stub? {
        lock.lock()
        defer { lock.unlock() }
        return stubs[path]
    }

    private static func markStopped(_ path: String) {
        lock.lock()
        defer { lock.unlock() }
        stopped.insert(path)
    }

    private let queue = DispatchQueue(label: "StreamingStubProtocol")
    private let cancelled = NSLock()
    private var isCancelled = false

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private var path: String { request.url?.path ?? "" }

    private var wasStopped: Bool {
        cancelled.lock()
        defer { cancelled.unlock() }
        return isCancelled
    }

    override func startLoading() {
        guard let stub = Self.stub(for: path), let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        nonisolated(unsafe) let this = self
        queue.asyncAfter(deadline: .now() + stub.headDelay) {
            this.deliverHead(stub: stub, url: url)
        }
    }

    private func deliverHead(stub: Stub, url: URL) {
        guard !wasStopped else { return }
        if let code = stub.failBeforeHead {
            client?.urlProtocol(self, didFailWithError: URLError(code))
            return
        }
        let response = HTTPURLResponse(
            url: url,
            statusCode: stub.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: stub.headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        send(stub.chunks[...], stub: stub)
    }

    private func send(_ chunks: ArraySlice<Data>, stub: Stub) {
        guard !wasStopped else { return }
        guard let chunk = chunks.first else {
            if let code = stub.failAfterChunks {
                client?.urlProtocol(self, didFailWithError: URLError(code))
            } else if !stub.hold {
                client?.urlProtocolDidFinishLoading(self)
            }
            return
        }
        client?.urlProtocol(self, didLoad: chunk)
        nonisolated(unsafe) let this = self
        queue.asyncAfter(deadline: .now() + stub.chunkInterval) {
            this.send(chunks.dropFirst(), stub: stub)
        }
    }

    override func stopLoading() {
        cancelled.lock()
        isCancelled = true
        cancelled.unlock()
        Self.markStopped(path)
    }
}
