import Foundation

/// A Server-Sent Event, as defined by the
/// [HTML living standard](https://html.spec.whatwg.org/multipage/server-sent-events.html).
public struct ServerSentEvent: Sendable, Equatable {
    /// The event type (`event:` field). `"message"` when the server did not send one.
    public var event: String
    /// The payload. Multiple `data:` lines are joined with `\n`.
    public var data: String
    /// The last event ID in effect when the event was dispatched (`EventSource.lastEventId`): it
    /// persists from one event to the next until the server sends another `id:`.
    public var id: String?
    /// The reconnection time, in milliseconds, if the server sent a `retry:` field in this event.
    public var retry: Int?

    /// Creates an event.
    public init(event: String = "message", data: String, id: String? = nil, retry: Int? = nil) {
        self.event = event
        self.data = data
        self.id = id
        self.retry = retry
    }
}

/// An incremental parser for the `text/event-stream` format, fed one line at a time.
///
/// - Comment lines (starting with `:`, commonly used as keep-alive) are ignored.
/// - Unknown fields are ignored; a line without `:` is a field with an empty value.
/// - One leading space after the colon is removed.
/// - An event is dispatched by an empty line only if it has at least one `data:` line; an event still
///   incomplete when the stream ends is discarded, as the specification requires.
public struct ServerSentEventParser: Sendable {
    /// The last `id:` received. Send it in a `Last-Event-ID` header to resume after a disconnection.
    public private(set) var lastEventID: String?
    /// The last valid `retry:` received, in milliseconds.
    public private(set) var reconnectionTime: Int?

    private var eventType: String?
    private var dataLines: [String] = []
    private var retry: Int?
    private var isFirstLine = true

    /// Creates a parser, optionally seeded with the last event ID of a previous connection.
    public init(lastEventID: String? = nil) {
        self.lastEventID = lastEventID
    }

    /// Processes a line (without terminator). Returns the event it dispatches, if any.
    public mutating func parse(line: String) -> ServerSentEvent? {
        var line = line
        if isFirstLine {
            isFirstLine = false
            if line.hasPrefix("\u{FEFF}") { line.removeFirst() }
        }

        if line.isEmpty { return dispatch() }
        if line.hasPrefix(":") { return nil }

        let field: Substring
        var value: Substring
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            value = line[line.index(after: colon)...]
            if value.hasPrefix(" ") { value = value.dropFirst() }
        } else {
            field = line[...]
            value = ""
        }

        switch field {
        case "event":
            eventType = String(value)
        case "data":
            dataLines.append(String(value))
        case "id":
            if !value.contains("\0") { lastEventID = String(value) }
        case "retry":
            if !value.isEmpty, value.allSatisfy({ $0.isASCII && $0.isNumber }), let milliseconds = Int(value) {
                retry = milliseconds
                reconnectionTime = milliseconds
            }
        default:
            break
        }
        return nil
    }

    private mutating func dispatch() -> ServerSentEvent? {
        defer {
            eventType = nil
            dataLines.removeAll()
            retry = nil
        }
        guard !dataLines.isEmpty else { return nil }
        return ServerSentEvent(
            event: eventType.flatMap { $0.isEmpty ? nil : $0 } ?? "message",
            data: dataLines.joined(separator: "\n"),
            id: lastEventID,
            retry: retry
        )
    }
}

/// An asynchronous sequence of ``ServerSentEvent`` built on a sequence of `Data` chunks.
///
/// Create it with ``Swift/AsyncSequence/serverSentEvents()``.
public struct ServerSentEventSequence<Base: AsyncSequence>: AsyncSequence where Base.Element == Data {
    public typealias Element = ServerSentEvent

    private let lines: LineSequence<Base>

    init(base: Base) {
        self.lines = LineSequence(base: base, omittingEmptyLines: false)
    }

    public func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(lines: lines.makeAsyncIterator())
    }

    public struct AsyncIterator: AsyncIteratorProtocol {
        private var lines: LineSequence<Base>.AsyncIterator
        private var parser = ServerSentEventParser()

        init(lines: LineSequence<Base>.AsyncIterator) {
            self.lines = lines
        }

        public mutating func next() async throws -> ServerSentEvent? {
            while let line = try await lines.next() {
                if let event = parser.parse(line: line) { return event }
            }
            return nil
        }
    }
}

extension ServerSentEventSequence: Sendable where Base: Sendable {}

extension AsyncSequence where Element == Data {
    /// Parses the chunks as a `text/event-stream`.
    public func serverSentEvents() -> ServerSentEventSequence<Self> {
        ServerSentEventSequence(base: self)
    }
}

extension StreamResponse {
    /// The body parsed as a `text/event-stream`. See ``Swift/AsyncSequence/serverSentEvents()``.
    public func serverSentEvents() -> ServerSentEventSequence<AsyncThrowingStream<Data, Error>> {
        body.serverSentEvents()
    }
}
