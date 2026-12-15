import Foundation

/// An asynchronous sequence decoding one `Decodable` value per line (NDJSON / JSON Lines).
///
/// Blank lines are skipped. A line that can not be decoded throws the `DecodingError` and ends the
/// sequence. Create it with ``Swift/AsyncSequence/jsonLines(of:decoder:)``.
public struct JSONLinesSequence<Base: AsyncSequence, Element: Decodable & Sendable>: AsyncSequence
    where Base.Element == Data {
    private let lines: LineSequence<Base>
    private let decoder: JSONDecoder

    init(base: Base, decoder: JSONDecoder) {
        self.lines = LineSequence(base: base, omittingEmptyLines: false)
        self.decoder = decoder
    }

    public func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(lines: lines.makeAsyncIterator(), decoder: decoder)
    }

    public struct AsyncIterator: AsyncIteratorProtocol {
        private var lines: LineSequence<Base>.AsyncIterator
        private let decoder: JSONDecoder

        init(lines: LineSequence<Base>.AsyncIterator, decoder: JSONDecoder) {
            self.lines = lines
            self.decoder = decoder
        }

        public mutating func next() async throws -> Element? {
            while let line = try await lines.next() {
                let data = Data(line.utf8)
                if data.allSatisfy({ $0 == 0x20 || $0 == 0x09 }) { continue }
                return try decoder.decode(Element.self, from: data)
            }
            return nil
        }
    }
}

extension JSONLinesSequence: Sendable where Base: Sendable {}

extension AsyncSequence where Element == Data {
    /// Decodes the chunks as newline-delimited JSON, one `T` per line.
    ///
    /// - Parameters:
    ///   - type: The type to decode.
    ///   - decoder: The decoder to use.
    public func jsonLines<T: Decodable & Sendable>(
        of type: T.Type = T.self,
        decoder: JSONDecoder = JSONDecoder()
    ) -> JSONLinesSequence<Self, T> {
        JSONLinesSequence(base: self, decoder: decoder)
    }
}

extension StreamResponse {
    /// The body decoded as newline-delimited JSON. See ``Swift/AsyncSequence/jsonLines(of:decoder:)``.
    public func jsonLines<T: Decodable & Sendable>(
        of type: T.Type = T.self,
        decoder: JSONDecoder = JSONDecoder()
    ) -> JSONLinesSequence<AsyncThrowingStream<Data, Error>, T> {
        body.jsonLines(of: type, decoder: decoder)
    }
}
