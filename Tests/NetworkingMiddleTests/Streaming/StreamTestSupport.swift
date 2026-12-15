import Foundation
@testable import NetworkingMiddle

func makeBody(_ chunks: [Data], failingWith error: Error? = nil) -> AsyncThrowingStream<Data, Error> {
    AsyncThrowingStream { continuation in
        chunks.forEach { continuation.yield($0) }
        continuation.finish(throwing: error)
    }
}

func makeBody(_ chunks: String...) -> AsyncThrowingStream<Data, Error> {
    makeBody(chunks.map { Data($0.utf8) })
}

func collect<S: AsyncSequence>(_ sequence: S) async throws -> [S.Element] {
    var result: [S.Element] = []
    for try await element in sequence { result.append(element) }
    return result
}
