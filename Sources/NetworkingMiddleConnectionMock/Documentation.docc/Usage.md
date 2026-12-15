# Usage

## Create the mock and stub a route

```swift
import NetworkingMiddle
import NetworkingMiddleConnectionMock

let service = MockNetworkService()

service.stub(
    .get("/users/1"),
    .json(#"{"id": 1, "name": "Amine"}"#)
)

let provider = NetworkProviderFactory.create(networkService: service)
let response = try await provider.request(
    baseURL: "https://api.example.com",
    request: RequestFactory.create(path: "/users/1", method: .get)
)
let user = try response.validate().decode(User.self, using: JSONDecoder())
```

## Stub responses

- Static factories on `MockResponse`: `.json(String)`, `.json(Encodable)`, `.text(_:)`,
  `.data(_:)`, `.empty(statusCode:)`, `.failure(_:)`.
- `delay` simulates latency. Cancelling a resumed task during the delay delivers
  `URLError.cancelled`.
- Passing several responses to a stub returns them in order and repeats the last one. Use this to
  test retry logic (503 then 200).

```swift
service.stub(
    .get("/retry"),
    .empty(statusCode: 503),
    .json(#"{"ok": true}"#)
)
```

For a response that depends on the request, pass a handler:

```swift
service.stub(.post("/echo")) { request in
    let body = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
    return .text("echo:\(body)", statusCode: 201)
}
```

## Match requests

`MockRequestMatcher` matches on method, path, query parameters, headers and an optional predicate.
A trailing `/*` matches a path prefix.

```swift
service.stub(.get("/users/1").withQuery(["page": "2"]), .json("[]"))
service.stub(.method(.get, path: "/users/*"), .json("[]"))
service.stub(.post("/login").withHeader("X-Client", value: "ios"), .empty(statusCode: 200))
service.stub(MockRequestMatcher { $0.url?.host == "api.example.com" }, .empty())
```

The most recently registered matching stub wins, so a test can override a shared stub.

## Assert on what was sent

```swift
XCTAssertEqual(service.requestCount, 1)
XCTAssertEqual(service.recordedRequests.first?.url?.absoluteString, "https://api.example.com/users/1")
XCTAssertEqual(service.recordedRequests(matching: .post("/login")).count, 1)

// For async code: wait until the request has been recorded.
let seen = await service.waitForRequests(1, timeout: 1)
```

Call `reset()` in `tearDown` to clear stubs and recorded requests. `removeAllStubs()` and
`clearRecordedRequests()` reset one side only.

## Unmatched requests

A request that matches no stub completes with `MockNetworkServiceError.noStubMatched(method:url:)`,
which `Response.validate()` throws.
