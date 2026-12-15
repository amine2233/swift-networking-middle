import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// A minimal HTTP/1.1 server bound to 127.0.0.1 that streams chunked response bodies.
///
/// The URLSession adapter is tested over real TCP connections (head, chunks, failures, hold),
/// which avoids URLProtocol quirks and exercises the same path as a production server.
final class LocalStreamingServer: @unchecked Sendable {
    struct Route: Sendable {
        var statusCode = 200
        var headers: [String: String] = [:]
        var chunks: [Data] = []
        /// Delay before the response head is sent.
        var headDelay: TimeInterval = 0
        /// Delay between chunks.
        var chunkInterval: TimeInterval = 0
        /// Close the connection without sending a response.
        var failBeforeHead = false
        /// Reset the connection after the chunks without terminating the chunked body.
        var failAfterChunks = false
        /// Keep the connection open after the chunks (no terminating chunk).
        var hold = false
    }

    enum ServerError: Error {
        case socket(Int32)
        case bind(Int32)
        case listen(Int32)
    }

    let port: UInt16
    private let listenFD: Int32
    private let lock = NSLock()
    private var routes: [String: Route] = [:]
    private var disconnectedPaths: Set<String> = []
    private var acceptThread: Thread?
    private var listenerClosed = false

    init() throws {
        #if canImport(Darwin)
        let streamType = SOCK_STREAM
        #else
        let streamType = Int32(SOCK_STREAM.rawValue)
        #endif

        let fd = socket(AF_INET, streamType, 0)
        guard fd >= 0 else { throw ServerError.socket(errno) }

        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_in()
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            let code = errno
            close(fd)
            throw ServerError.bind(code)
        }

        guard listen(fd, 16) == 0 else {
            let code = errno
            close(fd)
            throw ServerError.listen(code)
        }

        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &length)
            }
        }
        guard named == 0 else {
            let code = errno
            close(fd)
            throw ServerError.bind(code)
        }

        self.listenFD = fd
        self.port = UInt16(bigEndian: address.sin_port)

        let thread = Thread { [weak self] in self?.acceptLoop() }
        thread.name = "LocalStreamingServer"
        acceptThread = thread
        thread.start()
    }

    deinit {
        stop()
    }

    func register(_ route: Route, path: String) {
        lock.lock()
        routes[path] = route
        disconnectedPaths.remove(path)
        lock.unlock()
    }

    func didDisconnect(path: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return disconnectedPaths.contains(path)
    }

    func stop() {
        lock.lock()
        let shouldClose = !listenerClosed
        listenerClosed = true
        lock.unlock()
        if shouldClose {
            shutdown(listenFD, 2)
            close(listenFD)
        }
    }

    // MARK: - Server loop

    private func acceptLoop() {
        while true {
            var address = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let fd = withUnsafeMutablePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    accept(listenFD, $0, &length)
                }
            }
            if fd < 0 {
                if errno == EINTR { continue }
                return
            }
            #if canImport(Darwin)
            var noSignal: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
            #endif
            DispatchQueue.global().async { [weak self] in
                self?.handle(fd)
            }
        }
    }

    private func handle(_ fd: Int32) {
        defer { close(fd) }

        guard let head = readRequestHead(fd) else { return }
        let requestLine = head.split(separator: "\r\n").first ?? ""
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return }
        let target = String(parts[1])
        let path = String(target.split(separator: "?").first ?? Substring(target))

        guard let route = route(for: path) else {
            _ = writeAll(fd, Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n".utf8))
            return
        }

        if route.headDelay > 0, !waitBeforeHead(route.headDelay, fd: fd, path: path) {
            return
        }

        if route.failBeforeHead {
            abortConnection(fd)
            return
        }

        var headers = "HTTP/1.1 \(route.statusCode) \(statusText(route.statusCode))\r\n"
        headers += "Transfer-Encoding: chunked\r\n"
        headers += "Connection: close\r\n"
        // Darwin's URLSession buffers up to 512 bytes to sniff the MIME type before delivering the
        // response head when the type is missing or generic. `nosniff` + an explicit type makes it
        // deliver the head and each chunk immediately, like FoundationNetworking does on Linux.
        headers += "X-Content-Type-Options: nosniff\r\n"
        if !route.headers.keys.contains(where: { $0.lowercased() == "content-type" }) {
            headers += "Content-Type: text/plain; charset=utf-8\r\n"
        }
        for (name, value) in route.headers {
            headers += "\(name): \(value)\r\n"
        }
        headers += "\r\n"

        guard writeAll(fd, Data(headers.utf8)) else {
            markDisconnected(path)
            return
        }

        for chunk in route.chunks {
            var frame = Data("\(String(chunk.count, radix: 16))\r\n".utf8)
            frame.append(chunk)
            frame.append(Data("\r\n".utf8))
            guard writeAll(fd, frame) else {
                markDisconnected(path)
                return
            }
            if route.chunkInterval > 0 {
                usleep(UInt32(route.chunkInterval * 1_000_000))
            }
        }

        if route.failAfterChunks {
            // Give the client time to consume the head and chunks before the RST: on Darwin a reset
            // that races the unread head makes CFNetwork fail the task before the response is delivered.
            usleep(200_000)
            abortConnection(fd)
            return
        }

        if route.hold {
            waitForClientClose(fd, path: path)
            return
        }

        guard writeAll(fd, Data("0\r\n\r\n".utf8)) else {
            markDisconnected(path)
            return
        }
    }

    // MARK: - Helpers

    private func route(for path: String) -> Route? {
        lock.lock()
        defer { lock.unlock() }
        return routes[path]
    }

    private func markDisconnected(_ path: String) {
        lock.lock()
        disconnectedPaths.insert(path)
        lock.unlock()
    }

    private func readRequestHead(_ fd: Int32) -> String? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while data.count < 65_536 {
            let count = buffer.withUnsafeMutableBytes { raw in
                recv(fd, raw.baseAddress, raw.count, 0)
            }
            if count <= 0 {
                if count < 0, errno == EINTR { continue }
                return nil
            }
            data.append(contentsOf: buffer[0 ..< count])
            if let range = data.range(of: Data("\r\n\r\n".utf8)) {
                return String(decoding: data[..<range.lowerBound], as: UTF8.self)
            }
        }
        return nil
    }

    private func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return false }
            var offset = 0
            while offset < data.count {
                #if canImport(Darwin)
                let sent = send(fd, base + offset, data.count - offset, 0)
                #else
                let sent = send(fd, base + offset, data.count - offset, Int32(MSG_NOSIGNAL))
                #endif
                if sent <= 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += sent
            }
            return true
        }
    }

    private func abortConnection(_ fd: Int32) {
        var option = linger(l_onoff: 1, l_linger: 0)
        setsockopt(fd, SOL_SOCKET, SO_LINGER, &option, socklen_t(MemoryLayout<linger>.size))
    }

    private func waitBeforeHead(_ delay: TimeInterval, fd: Int32, path: String) -> Bool {
        let deadline = Date().addingTimeInterval(delay)
        while Date() < deadline {
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            _ = poll(&descriptor, 1, 50)
            if descriptor.revents & Int16(POLLIN | POLLHUP) != 0 {
                var byte: UInt8 = 0
                let peeked = recv(fd, &byte, 1, Int32(MSG_PEEK))
                if peeked == 0 {
                    markDisconnected(path)
                    return false
                }
            }
        }
        return true
    }

    private func waitForClientClose(_ fd: Int32, path: String) {
        while true {
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let result = poll(&descriptor, 1, 50)
            if result < 0 {
                if errno == EINTR { continue }
                markDisconnected(path)
                return
            }
            if result == 0 { continue }

            var byte: UInt8 = 0
            let peeked = recv(fd, &byte, 1, Int32(MSG_PEEK))
            if peeked == 0 {
                markDisconnected(path)
                return
            }
            if peeked < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR { continue }
                markDisconnected(path)
                return
            }
            // Drain any request data the client sent after the head (for example a body).
            var drain = [UInt8](repeating: 0, count: 256)
            _ = recv(fd, &drain, drain.count, 0)
        }
    }

    private func statusText(_ statusCode: Int) -> String {
        switch statusCode {
        case 200: "OK"
        case 201: "Created"
        case 204: "No Content"
        case 404: "Not Found"
        case 500: "Internal Server Error"
        case 503: "Service Unavailable"
        default: "Status"
        }
    }
}
