import XCTest
@testable import NetworkingMiddle
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class ResponseDecodingTests: XCTestCase {
    private struct User: Codable, Equatable { let id: Int }

    private func response(body: String?, status: Int = 200, error: Error? = nil) -> ResponseDefault {
        ResponseDefault(request: .empty, statusCode: status, body: body.map { Data($0.utf8) }, error: error)
    }

    func testDecodeSucceeds() throws {
        let user = try response(body: #"{"id":7}"#).decode(User.self, using: JSONDecoder())
        XCTAssertEqual(user, User(id: 7))
    }

    func testDecodeWithoutBodyThrowsAPIError() {
        XCTAssertThrowsError(try response(body: nil).decode(User.self, using: JSONDecoder())) { error in
            guard case .response = error as? APIError else { return XCTFail("Unexpected error \(error)") }
        }
    }

    func testDecodeResultWrapsDecodingFailureInParserError() {
        let result = response(body: #"{"id":"x"}"#).decodeResult(User.self, using: JSONDecoder())
        guard case let .failure(error) = result, case let .parser(underlying) = error as? APIError else {
            return XCTFail("Unexpected result \(result)")
        }
        XCTAssertTrue(underlying is DecodingError)
    }

    func testResultAndMapError() {
        struct Boom: Error {}
        struct Mapped: Error, Equatable {}

        XCTAssertNoThrow(try response(body: nil).result().get())
        let failed = response(body: nil, error: Boom()).mapError { _ in Mapped() }
        guard case let .failure(error) = failed else { return XCTFail("Expected failure") }
        XCTAssertEqual(error, Mapped())
    }

    func testUnauthenticatedAndUnauthorizedChecks() {
        XCTAssertThrowsError(try response(body: nil, status: 401).unauthenticated())
        XCTAssertThrowsError(try response(body: nil, status: 403).unauthorized())
        XCTAssertNoThrow(try response(body: nil, status: 200).unauthenticated())
    }

    func testDescriptionContainsStatusAndBody() {
        let description = response(body: "hello", status: 202).description
        XCTAssertTrue(description.contains("StatusCode: 202"))
        XCTAssertTrue(description.contains("hello"))
    }
}
