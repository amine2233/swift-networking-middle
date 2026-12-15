import XCTest
@testable import NetworkingMiddle
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class RequestURLRequestTests: XCTestCase {
    func testURLJoinsBaseAndPathWithoutDuplicatedSlashes() async throws {
        for (base, path) in [
            ("https://example.com", "users"), ("https://example.com/", "/users"),
            ("https://example.com", "/users"), ("https://example.com/", "users")
        ] {
            let urlRequest = try await RequestFactory.create(path: path, method: .get).asURLRequest(baseURL: base)
            XCTAssertEqual(urlRequest.url?.absoluteString, "https://example.com/users", "\(base) + \(path)")
        }
    }

    func testMethodAndHeadersAreApplied() async throws {
        let request = RequestFactory.create(
            path: "/users",
            method: .put,
            headers: ["Accept": "application/json"]
        )
        .authorised(bearer: "abc")

        let urlRequest = try await request.asURLRequest(baseURL: "https://example.com")

        XCTAssertEqual(urlRequest.httpMethod, "PUT")
        XCTAssertEqual(urlRequest.value(forHTTPHeaderField: "Accept"), "application/json")
        XCTAssertEqual(urlRequest.value(forHTTPHeaderField: "Authorization"), "Bearer abc")
    }

    func testSetNilHeaderRemovesIt() {
        let request = RequestFactory.create(path: "/", method: .get, headers: ["X-A": "1"])
            .set(nil, forHttpHeaderKey: "X-A")
        XCTAssertNil(request.headers["X-A"])
    }

    func testEncodableBodySetsJSONContentTypeAndPayload() async throws {
        struct Payload: Encodable, Sendable { let name: String }
        let request = RequestFactory.create(
            path: "/users",
            method: .post,
            body: RequestBodyFactory.encodableBody(model: Payload(name: "Ada"))
        )

        let urlRequest = try await request.asURLRequest(baseURL: "https://example.com")

        XCTAssertEqual(urlRequest.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(String(data: urlRequest.httpBody ?? Data(), encoding: .utf8), #"{"name":"Ada"}"#)
    }

    func testInvalidJSONBodyIsWrappedInAPIError() async {
        let request = RequestFactory.create(
            path: "/users",
            method: .post,
            // Date is Sendable but not JSON-serializable: RequestBody validates it and throws a catchable error
            // (before that guard, Darwin raised an uncatchable NSInvalidArgumentException and crashed).
            body: RequestBodyFactory.jsonBody(model: ["when": Date()])
        )

        do {
            _ = try await request.asURLRequest(baseURL: "https://example.com")
            XCTFail("Expected an error")
        } catch let APIError.body(underlying) {
            XCTAssertNotNil(underlying)
        } catch {
            XCTFail("Unexpected error \(error)")
        }
    }

    func testInvalidBaseURLThrowsRequestError() async {
        do {
            _ = try await RequestFactory.create(path: "/x", method: .get).asURLRequest(baseURL: "http://exa mple.com")
            XCTFail("Expected an error")
        } catch let RequestError.invalidURL(url) {
            XCTAssertTrue(url.contains("exa mple"))
        } catch {
            XCTFail("Unexpected error \(error)")
        }
    }
}
