import Foundation

/// Splits chunks of bytes into lines, whatever the chunk boundaries are.
///
/// A line ends with `\n`, `\r\n` or `\r` (the three terminators accepted by the Server-Sent Events
/// specification). A `\r\n` pair split across two chunks is handled. Bytes are decoded as UTF-8 only
/// once a line is complete, so a multi-byte character split across two chunks is never corrupted;
/// invalid sequences are replaced by U+FFFD.
public struct LineSplitter: Sendable {
    private var current: [UInt8] = []
    private var previousWasCarriageReturn = false

    /// Creates an empty splitter.
    public init() {}

    /// Feeds a chunk and returns the lines it completes (terminators removed, empty lines included).
    public mutating func append(_ data: Data) -> [String] {
        var lines: [String] = []
        for byte in data {
            if previousWasCarriageReturn {
                previousWasCarriageReturn = false
                if byte == 0x0A { continue } // second half of "\r\n"
            }
            switch byte {
            case 0x0A:
                lines.append(flush())
            case 0x0D:
                lines.append(flush())
                previousWasCarriageReturn = true
            default:
                current.append(byte)
            }
        }
        return lines
    }

    /// Returns the last, unterminated, line if any. Call it when the input is exhausted.
    public mutating func finish() -> String? {
        previousWasCarriageReturn = false
        return current.isEmpty ? nil : flush()
    }

    private mutating func flush() -> String {
        defer { current.removeAll(keepingCapacity: true) }
        return String(decoding: current, as: UTF8.self)
    }
}

/// An asynchronous sequence of lines built on a sequence of `Data` chunks.
///
/// Create it with ``Swift/AsyncSequence/lines(omittingEmptyLines:)``.
public struct LineSequence<Base: AsyncSequence>: AsyncSequence where Base.Element == Data {
    public typealias Element = String

    private let base: Base
    private let omittingEmptyLines: Bool

    init(base: Base, omittingEmptyLines: Bool) {
        self.base = base
        self.omittingEmptyLines = omittingEmptyLines
    }

    public func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(base: base.makeAsyncIterator(), omittingEmptyLines: omittingEmptyLines)
    }

    public struct AsyncIterator: AsyncIteratorProtocol {
        private var base: Base.AsyncIterator
        private let omittingEmptyLines: Bool
        private var splitter = LineSplitter()
        private var pending: [String] = []
        private var pendingIndex = 0
        private var finished = false

        init(base: Base.AsyncIterator, omittingEmptyLines: Bool) {
            self.base = base
            self.omittingEmptyLines = omittingEmptyLines
        }

        public mutating func next() async throws -> String? {
            while true {
                if pendingIndex < pending.count {
                    defer { pendingIndex += 1 }
                    return pending[pendingIndex]
                }
                if finished { return nil }

                pending.removeAll(keepingCapacity: true)
                pendingIndex = 0

                if let chunk = try await base.next() {
                    pending = splitter.append(chunk)
                } else {
                    // `AsyncThrowingStream` ends silently when the consumer is cancelled: surface it
                    // instead of emitting a truncated last line.
                    try Task.checkCancellation()
                    finished = true
                    if let last = splitter.finish() { pending = [last] }
                }
                if omittingEmptyLines { pending.removeAll(where: \.isEmpty) }
            }
        }
    }
}

extension LineSequence: Sendable where Base: Sendable {}

extension AsyncSequence where Element == Data {
    /// Splits the chunks into lines.
    ///
    /// - Parameter omittingEmptyLines: Skip empty lines. Default `false`.
    public func lines(omittingEmptyLines: Bool = false) -> LineSequence<Self> {
        LineSequence(base: self, omittingEmptyLines: omittingEmptyLines)
    }
}

extension StreamResponse {
    /// The body split into lines. See ``Swift/AsyncSequence/lines(omittingEmptyLines:)``.
    public func lines(omittingEmptyLines: Bool = false) -> LineSequence<AsyncThrowingStream<Data, Error>> {
        body.lines(omittingEmptyLines: omittingEmptyLines)
    }
}
