# Network Middle

The framework use to request Network API.

## Installation

Add this package to your Package.swift as dependency and to your target.

```swift
dependencies: [
    .package(
        url: "https://github.com/amine2233/swift-networking-middle.git",
        from: "1.1.0"
    )
],
targets: [
    .target(name: "App", dependencies: [
        .product(name: "NetworkingMiddle", package: "networking-middle"),
        // Optional: URLSession implementation of the streaming contract
        .product(name: "NetworkingMiddleURLSession", package: "networking-middle"),
    ]),
    .testTarget(name: "AppTests", dependencies: [
        .product(name: "NetworkingMiddleTesting", package: "networking-middle"),
        .product(name: "NetworkingMiddleMocking", package: "networking-middle"),
        .product(name: "NetworkingMiddleConnectionMock", package: "networking-middle")
    ])
]
```

Import in your code

```swift
import NetworkingMiddle
```

Import in your tests code

```swift
import NetworkingMiddleTesting
import NetworkingMiddleMocking
import NetworkingMiddleConnectionMock
```

## Streaming

`request(baseURL:request:)` buffers the whole body. To consume it progressively (Server-Sent Events,
NDJSON, LLM token streams…) create a `StreamingNetworkProvider`. The transport is injected: the core
module only defines the `NetworkStreamingService` contract, `NetworkingMiddleURLSession` provides the
`URLSession` implementation (Apple platforms **and** Linux).

```swift
import NetworkingMiddle
import NetworkingMiddleURLSession

let provider = NetworkProviderFactory.createStreaming(
    networkService: URLSession.shared,
    streamingService: URLSessionStreamingService(),
    modifiers: [RequestModifierFactory.bearerToken(token: token)],           // also applied to streams
    streamInterceptors: [StreamInterceptorFactory.logger { print($0) }]      // streaming counterpart of Interceptor
)

let response = try await provider.stream(
    baseURL: "https://api.example.com",
    request: RequestFactory.create(path: "/events", method: .get)
)
// `response.statusCode` / `response.headers` are available here; a non-2xx status has already thrown
// `NetworkStreamError.unacceptableStatusCode(_:body:)` and nothing was streamed.

for try await event in response.serverSentEvents() {   // event, data (multi-line), id, retry
    print(event.event, event.data)
}

struct Tick: Decodable, Sendable { let id: Int }
for try await tick in response.jsonLines(of: Tick.self) { }   // NDJSON, instead of the loop above
for try await line in response.lines() { }                    // raw lines
for try await chunk in response.body { }                      // raw network chunks (Data)
```

- `RequestModifier`s apply to streamed requests; `Interceptor`s do not (they work on a fully buffered
  `Response`): use `StreamInterceptor` / `provider.interceptStream { baseURL, request, next in … }`.
- Cancelling the consuming `Task` (or leaving the loop) cancels the network task.
- The body is not back-pressured by `URLSession`: consume it promptly.
- Apple platforms: `URLSession` buffers up to 512 bytes to sniff the MIME type before delivering the
  response head when `Content-Type` is missing or generic. Streaming endpoints should send an explicit
  type (`text/event-stream`, `application/x-ndjson`…) or `X-Content-Type-Options: nosniff`.
- On Linux, `import FoundationNetworking` where you use `URLSession`.
- Tests: `NetworkStreamingServiceMock` (`NetworkingMiddleTesting`) replays a scripted stream.

See the DocC article *Streaming* for the details.

## Examples

[`Examples/`](Examples) is a separate package with runnable examples on `URLSession` and on
[AsyncHTTPClient](https://github.com/swift-server/async-http-client) (with an adapter implementing the
library contracts): modifiers, interceptors, GET/POST, streaming.

```bash
cd Examples && swift run URLSessionExample && swift run AsyncHTTPClientExample
```

## Mock the network connection

`NetworkingMiddleConnectionMock` provides a `NetworkService` test double: stub routes, plug it into
a `NetworkProvider`, and the whole pipeline (modifiers, interceptors, decoding) runs unchanged
without network access.

```swift
let service = MockNetworkService()
service.stub(.get("/users/1"), .json(#"{"id": 1}"#))

let provider = NetworkProviderFactory.create(networkService: service)
let response = try await provider.request(
    baseURL: "https://api.example.com",
    request: RequestFactory.create(path: "/users/1", method: .get)
)
let user = try response.validate().decode(User.self, using: JSONDecoder())
XCTAssertEqual(service.requestCount, 1)
```

A stub can return several responses in order (last one repeats), a handler, a delay, or a transport
failure. See `MockResponse` and `MockRequestMatcher` for the full API.

### Simulate the state of the connection

`service.condition` is applied before the stubs and can be changed at any time during a test:

```swift
service.condition = .offline          // URLError.notConnectedToInternet
service.condition = .timeout          // URLError.timedOut
service.condition = .connectionLost   // URLError.networkConnectionLost
service.condition = .dnsFailure       // URLError.cannotFindHost
service.condition = .latency(1.5)     // stubs answer 1.5 s later
service.condition = .flaky(failures: 2, error: .networkConnectionLost) // 2 failures, then .online
service.condition = .online
```

### Connectivity monitoring

`NetworkingMiddle` declares the `NetworkConnectivityMonitoring` protocol (`currentStatus` and an
`AsyncStream` of `NetworkConnectivityStatus`). On Apple platforms `NWPathConnectivityMonitor` is the
real implementation, built on `NWPathMonitor` (it is not available on Linux). In tests, use
`MockConnectivityMonitor` and optionally link it to the mock service:

```swift
let monitor = MockConnectivityMonitor()
let service = MockNetworkService(connectivity: monitor)

monitor.goOffline()   // requests now fail with URLError.notConnectedToInternet
monitor.goOnline()    // requests reach the stubs again
monitor.send(.init(.satisfied, isExpensive: true)) // e.g. cellular
```
