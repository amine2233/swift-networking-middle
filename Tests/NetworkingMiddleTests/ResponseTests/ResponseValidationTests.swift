import XCTest
@testable import NetworkingMiddle

final class ResponseValidationTests: XCTestCase {
    private func makeResponse(
        statusCode: Int,
        body: Data? = nil,
        error: Error? = nil
    ) -> ResponseDefault {
        ResponseDefault(
            request: .empty,
            statusCode: statusCode,
            body: body,
            error: error
        )
    }

    func testValidateStatusCodeAcceptsSuccessRange() throws {
        for code in [200, 201, 204, 299] {
            XCTAssertNoThrow(try makeResponse(statusCode: code).validateStatusCode(), "code \(code)")
        }
    }

    func testValidateStatusCodeRejectsClientAndServerErrors() {
        let body = Data("boom".utf8)
        for code in [301, 400, 404, 500, 503] {
            XCTAssertThrowsError(try makeResponse(statusCode: code, body: body).validateStatusCode()) { error in
                guard let apiError = error as? APIError, case let .httpStatus(statusCode, errorBody) = apiError
                else { return XCTFail("Unexpected error \(error)") }
                XCTAssertEqual(statusCode, code)
                XCTAssertEqual(errorBody, body)
                XCTAssertEqual(apiError.httpStatusCode, code)
                XCTAssertEqual(apiError.responseBody, body)
            }
        }
    }

    func testValidateStatusCodeHonoursCustomRange() throws {
        XCTAssertNoThrow(try makeResponse(statusCode: 404).validateStatusCode(in: 200..<500))
        XCTAssertThrowsError(try makeResponse(statusCode: 500).validateStatusCode(in: 200..<500))
    }

    func testValidateStatusCodePrefersTransportError() {
        struct Boom: Error {}
        XCTAssertThrowsError(
            try makeResponse(statusCode: 200, error: Boom()).validateStatusCode()
        ) { error in
            XCTAssertTrue(error is Boom)
        }
    }

    func testErrorBodyCanBeDecodedAfterFailure() throws {
        struct Payload: Decodable, Equatable { let message: String }
        let response = makeResponse(statusCode: 422, body: Data(#"{"message":"nope"}"#.utf8))
        XCTAssertThrowsError(try response.validateStatusCode())
        XCTAssertEqual(try response.decodeError(Payload.self, using: JSONDecoder()), Payload(message: "nope"))
    }

    func testErrorDescriptionIsMeaningful() {
        let error = APIError.httpStatus(statusCode: 503, body: Data([1, 2, 3]))
        XCTAssertEqual(error.localizedDescription, "Unexpected HTTP status code 503 (body: 3 bytes)")
        XCTAssertEqual(APIError.unauthenticated.httpStatusCode, 401)
        XCTAssertEqual(APIError.unauthorized.httpStatusCode, 403)
        XCTAssertNil(APIError.unknown.httpStatusCode)
    }
}
