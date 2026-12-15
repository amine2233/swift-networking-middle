// Example A: NetworkingMiddle on top of URLSession.
//
//   swift run URLSessionExample        (from the Examples/ directory)
//
// It shows how to
//   1. build a provider with the factory, request modifiers and interceptors,
//   2. GET and decode JSON,
//   3. POST a body,
//   4. stream (NDJSON and Server-Sent Events) and handle a rejected status.

import Foundation
import NetworkingMiddle
import NetworkingMiddleURLSession
#if canImport(FoundationNetworking)
import FoundationNetworking // URLSession on Linux
#endif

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

// MARK: - 1. Build the provider

// `createStreaming` takes two transports: the one used by `request(...)` (URLSession already
// conforms to `NetworkService`) and the one used by `stream(...)` (URLSession adapter).
let provider = NetworkProviderFactory.createStreaming(
    networkService: URLSession.shared,
    streamingService: URLSessionStreamingService(),
    // Modifiers run before every request, regular AND streamed.
    modifiers: [
        RequestModifierFactory.bearerToken(token: "demo-token"),
        RequestModifierFactory.header(forHttpHeaderKey: "X-Example", value: "URLSessionExample")
    ],
    // Interceptors wrap regular requests only...
    interceptors: [
        InterceptorFactory.interceptorTimeLogger { print("  [interceptor] \($0)") }
    ],
    // ...stream interceptors wrap the opening of streamed requests.
    streamInterceptors: [
        StreamInterceptorFactory.logger { print("  [stream-interceptor] \($0)") }
    ]
)

// MARK: - 2. GET + decode

print("\n== GET https://httpbin.org/get?page=1")
do {
    let request = RequestFactory.create(
        path: "/get",
        method: .get,
        parameters: RequestParametersFactory.queryParameters(query: ["page": "1"])
    )
    let response = try await provider.request(baseURL: "https://httpbin.org", request: request)
    // `validate()` only rethrows a transport error, the status code is yours to check.
    guard (200 ..< 300).contains(response.statusCode) else { fatalError("HTTP \(response.statusCode)") }
    let echo = try response.decode(GetEcho.self, using: JSONDecoder())
    print("  status:        \(response.statusCode)")
    print("  args:          \(echo.args)")
    print("  Authorization: \(echo.headers["Authorization"] ?? "-")   <- added by the bearer modifier")
    print("  X-Example:     \(echo.headers["X-Example"] ?? "-")   <- added by the header modifier")
}

// MARK: - 3. POST with a JSON body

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

// MARK: - 4. Streaming

print("\n== STREAM NDJSON https://httpbin.org/stream/3")
do {
    let response = try await provider.stream(
        baseURL: "https://httpbin.org",
        request: RequestFactory.create(path: "/stream/3", method: .get)
    )
    // The head is available now, the body keeps arriving.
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
    // Thrown BEFORE any body is streamed.
    print("  rejected with HTTP \(status) (\(body.count) bytes of error body)")
}

print("\n== STREAM then stop early (cancels the network task)")
do {
    let response = try await provider.stream(
        baseURL: "https://httpbin.org",
        request: RequestFactory.create(path: "/drip", method: .get, parameters: RequestParametersFactory.queryParameters(
            query: ["numbytes": "50", "duration": "10", "delay": "0"]
        ))
    )
    var received = 0
    for try await chunk in response.body {
        received += chunk.count
        if received >= 5 { break } // leaving the loop cancels the transfer, no need to wait 10 s
    }
    print("  stopped after \(received) bytes")
}
