import XCTest
@testable import NetworkingMiddle
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class QueryAndFormEncodingTests: XCTestCase {
    private let base = URLRequest(url: URL(string: "https://example.com/search")!)

    private func formBody(_ data: [String: any Sendable]) -> String {
        let request = FormBodyRequest(data).apply(urlRequest: base)
        return String(data: request.httpBody ?? Data(), encoding: .utf8) ?? ""
    }

    // MARK: Form body

    func testFormBodyEscapesReservedCharactersInValues() {
        XCTAssertEqual(formBody(["q": "a&b=c+d"]), "q=a%26b%3Dc%2Bd")
    }

    func testFormBodyEscapesKeysAndNonASCII() {
        XCTAssertEqual(formBody(["k&1": "x y", "name": "é"]), "k%261=x%20y&name=%C3%A9")
    }

    func testFormBodyIsSortedAndSetsContentType() {
        let request = FormBodyRequest(["b": 2, "a": true, "c": "x"]).apply(urlRequest: base)
        XCTAssertEqual(String(data: request.httpBody!, encoding: .utf8), "a=true&b=2&c=x")
        XCTAssertEqual(
            request.value(forHTTPHeaderField: "Content-Type"),
            "application/x-www-form-urlencoded;charset=UTF-8"
        )
    }

    func testFormBodyRoundTripsThroughURLComponents() throws {
        let original = ["q": "a&b=c+d é#frag", "other": "100%"]
        var components = URLComponents()
        components.percentEncodedQuery = formBody(original)
        let decoded = Dictionary(
            uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        )
        XCTAssertEqual(decoded, original)
    }

    // MARK: Query parameters

    func testQueryParametersEscapePlusAndAmpersand() {
        let request = QueryParameters(["q": "a&b=c+d é"]).apply(urlRequest: base)
        XCTAssertEqual(request.url?.absoluteString, "https://example.com/search?q=a%26b%3Dc%2Bd%20%C3%A9")
    }

    func testQueryParametersAreSortedForDeterministicURLs() {
        let request = QueryParameters(["b": "2", "a": "1", "c": "3"]).apply(urlRequest: base)
        XCTAssertEqual(request.url?.absoluteString, "https://example.com/search?a=1&b=2&c=3")
    }

    func testQueryParametersPreserveExistingQuery() {
        var existing = base
        existing.url = URL(string: "https://example.com/search?page=1&tag=a+b")
        let request = QueryParameters(["q": "x"]).apply(urlRequest: existing)
        XCTAssertEqual(request.url?.absoluteString, "https://example.com/search?page=1&tag=a+b&q=x")
    }

    func testEmptyQueryLeavesURLUntouched() {
        let request = QueryParameters([:]).apply(urlRequest: base)
        XCTAssertEqual(request.url?.absoluteString, "https://example.com/search")
    }

    func testEncodableQueryEscapesPlusAndIsSorted() throws {
        struct Query: Encodable, Sendable {
            let z: String
            let a: Int
        }
        let request = try QueryParametersEncodable(Query(z: "a+b", a: 1)).apply(urlRequest: base)
        XCTAssertEqual(request.url?.absoluteString, "https://example.com/search?a=1&z=a%2Bb")
    }
}
