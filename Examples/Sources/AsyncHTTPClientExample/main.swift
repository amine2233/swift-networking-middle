// Example B: NetworkingMiddle on top of AsyncHTTPClient (swift-server/async-http-client).
//
//   swift run AsyncHTTPClientExample        (from the Examples/ directory)
//
// The library has no dependency on AsyncHTTPClient: `AsyncHTTPClientService` (in this example
// target) implements the library contracts, `NetworkService` and `NetworkStreamingService`, on top
// of `HTTPClient`. Everything else is identical to Example A: that is the point of the contracts.

import AsyncHTTPClient
import Foundation
import NetworkingMiddle

// MARK: - Models (httpbin.org echoes what it receives)

struct GetEcho: Decodable {
    let args: [String: String]
    let headers: [String: String]
    let url: String
}

struct NewUser: Codable, Sendable {
    let name: String
    let email: String
}

struct PostEcho: Decodable {
    let json: NewUser
}

struct StreamItem: Decodable, Sendable {
    let id: Int
    let url: String
}

// MARK: - The HTTPClient lifecycle
//
// An `HTTPClient` MUST be shut down before it is deallocated, otherwise AsyncHTTPClient crashes
// (precondition) in debug builds. The adapter does not own the client, so the owner shuts it down:
// `run` creates it, uses it, and always shuts it down, even when a scenario throws.

func run() async throws {
    let client = HTTPClient(eventLoopGroupProvider: .singleton)
    do {
        try await scenarios(client: client)
    } catch {
        try? await client.shutdown()
        throw error
    }
    try await client.shutdown()
}

// MARK: - Scenarios

func scenarios(client: HTTPClient) async throws {
    // 1. Build the provider: the same adapter instance is the `NetworkService` AND the
    //    `NetworkStreamingService`.
    let transport = AsyncHTTPClientService(client: client)
    let provider = NetworkProviderFactory.createStreaming(
        networkService: transport,
        streamingService: transport,
        modifiers: [
            RequestModifierFactory.bearerToken(token: "demo-token"),
            RequestModifierFactory.header(forHttpHeaderKey: "X-Example", value: "AsyncHTTPClientExample")
        ],
        interceptors: [
            InterceptorFactory.interceptorTimeLogger { print("  [interceptor] \($0)") }
        ],
        streamInterceptors: [
            StreamInterceptorFactory.logger { print("  [stream-interceptor] \($0)") }
        ]
    )

    // 2. GET + decode
    print("\n== GET https://httpbin.org/get?page=1")
    do {
        let request = RequestFactory.create(
            path: "/get",
            method: .get,
            parameters: RequestParametersFactory.queryParameters(query: ["page": "1"])
        )
        let response = try await provider.request(baseURL: "https://httpbin.org", request: request)
        guard (200 ..< 300).contains(response.statusCode) else { fatalError("HTTP \(response.statusCode)") }
        let echo = try response.decode(GetEcho.self, using: JSONDecoder())
        print("  status:        \(response.statusCode)")
        print("  args:          \(echo.args)")
        print("  Authorization: \(echo.headers["Authorization"] ?? "-")   <- added by the bearer modifier")
        print("  X-Example:     \(echo.headers["X-Example"] ?? "-")   <- added by the header modifier")
    }

    // 3. POST with a JSON body
    print("\n== POST https://httpbin.org/post")
    do {
        let request = RequestFactory.create(
            path: "/post",
            method: .post,
            body: RequestBodyFactory.encodableBody(model: NewUser(name: "Ada", email: "ada@example.com"))
        )
        let response = try await provider.request(baseURL: "https://httpbin.org", request: request)
        let echo = try response.decode(PostEcho.self, using: JSONDecoder())
        print("  status: \(response.statusCode)")
        print("  server received: \(echo.json)")
    }

    // 4. Streaming: `response.body` of AsyncHTTPClient (an AsyncSequence of ByteBuffer) is bridged
    //    by the adapter to the library's `AsyncThrowingStream<Data, Error>`.
    print("\n== STREAM NDJSON https://httpbin.org/stream/3")
    do {
        let response = try await provider.stream(
            baseURL: "https://httpbin.org",
            request: RequestFactory.create(path: "/stream/3", method: .get)
        )
        print("  head: \(response.statusCode) \(response.value(forHTTPHeaderField: "Content-Type") ?? "-")")
        for try await item in response.jsonLines(of: StreamItem.self) {
            print("  item #\(item.id) \(item.url)")
        }
    }

    print("\n== STREAM Server-Sent Events https://postman-echo.com/server-events/3")
    do {
        let request = RequestFactory.create(
            path: "/server-events/3",
            method: .get,
            headers: ["Accept": "text/event-stream"]
        )
        let response = try await provider.stream(baseURL: "https://postman-echo.com", request: request)
        for try await event in response.serverSentEvents() {
            print("  event=\(event.event) id=\(event.id ?? "-") data=\(event.data)")
        }
    }

    print("\n== STREAM with a rejected status https://httpbin.org/status/503")
    do {
        _ = try await provider.stream(
            baseURL: "https://httpbin.org",
            request: RequestFactory.create(path: "/status/503", method: .get)
        )
    } catch let NetworkStreamError.unacceptableStatusCode(status, body) {
        print("  rejected with HTTP \(status) (\(body.count) bytes of error body)")
    }

    print("\n== STREAM then stop early (cancels the request)")
    do {
        let response = try await provider.stream(
            baseURL: "https://httpbin.org",
            request: RequestFactory.create(
                path: "/drip",
                method: .get,
                parameters: RequestParametersFactory.queryParameters(
                    query: ["numbytes": "50", "duration": "10", "delay": "0"]
                )
            )
        )
        var received = 0
        for try await chunk in response.body {
            received += chunk.count
            if received >= 5 { break }
        }
        print("  stopped after \(received) bytes")
    }
}

try await run()
