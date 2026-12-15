# Streaming

Consume a response body progressively: Server-Sent Events, NDJSON, LLM token streams, long polling…

## Overview

`NetworkProvider.request(baseURL:request:)` buffers the whole body in a ``Response``. For responses that
are large or never end, use a ``StreamingNetworkProvider``: the call returns as soon as the response head
(status code and headers) is received, and ``StreamResponse/body`` delivers the data as it arrives.

```swift
let provider = NetworkProviderFactory.createStreaming(
    networkService: URLSession.shared,
    streamingService: URLSessionStreamingService(),   // from NetworkingMiddleURLSession
    modifiers: [RequestModifierFactory.bearerToken(token: token)],
    streamInterceptors: [StreamInterceptorFactory.logger { print($0) }]
)

let response = try await provider.stream(
    baseURL: "https://api.example.com",
    request: RequestFactory.create(path: "/events", method: .get)
)

for try await event in response.serverSentEvents() {
    print(event.event, event.data)
}
```

## Architecture

| Layer | Type | Module |
| --- | --- | --- |
| Contract (transport) | ``NetworkStreamingService`` | `NetworkingMiddle` |
| Contract (provider) | ``StreamingNetworkProvider``, ``StreamInterceptor`` | `NetworkingMiddle` |
| Policy | status validation, modifiers, interceptor chain | `NetworkingMiddle` |
| Infrastructure | `URLSessionStreamingService` | `NetworkingMiddleURLSession` |
| Test double | `NetworkStreamingServiceMock` | `NetworkingMiddleTesting` |

The core module has no dependency on a concrete transport. Another engine (AsyncHTTPClient,
swift-nio…) only has to implement ``NetworkStreamingService``.

## Request flow

```
stream(baseURL:request:)
  → RequestModifiers            (the same ones as request(baseURL:request:))
  → StreamInterceptors          (same nesting as Interceptor: first added is outermost)
  → NetworkStreamingService.stream(request:)   → head received
  → status code validation      (NetworkClientConfiguration.Streaming)
  → StreamResponse (body keeps streaming)
```

- ``RequestModifier``s apply to streamed requests.
- ``Interceptor``s do **not** apply: they return a fully buffered ``Response``. Use
  ``StreamInterceptor`` (``StreamingNetworkProvider/interceptStream(action:)``) instead. It runs once per
  stream, around the opening, and can wrap the body with ``StreamResponse/replacingBody(with:)``.
- A status outside `NetworkClientConfiguration.Streaming.acceptableStatusCodes` (default `200..<300`)
  throws ``NetworkStreamError/unacceptableStatusCode(_:body:)`` **before** any body is streamed. The error
  carries the (bounded) error body.

## Cancellation

Cancelling the task that iterates the body, or leaving the loop, cancels the underlying network task.
Cancelling the task that awaits `stream(baseURL:request:)` before the head throws `CancellationError`.

## Parsing helpers

Chunk boundaries are arbitrary, the helpers work on any `AsyncSequence` of `Data`:

- ``LineSplitter`` / `lines(omittingEmptyLines:)`: `\n`, `\r\n` and `\r`, UTF-8 safe across chunks.
- ``ServerSentEventParser`` / `serverSentEvents()`: `event`, `data` (multi-line), `id`, `retry`,
  comments, as defined by the HTML standard. `parser.lastEventID` supports `Last-Event-ID` reconnection.
- ``JSONLinesSequence`` / `jsonLines(of:decoder:)`: one `Decodable` per line (NDJSON).

## Testing

`NetworkStreamingServiceMock` (module `NetworkingMiddleTesting`) plays a scripted response: chunks, a
failure, or a body held open to test cancellation, and records the requests it received.

## Topics

- ``StreamingNetworkProvider``
- ``NetworkStreamingService``
- ``StreamResponse``
- ``StreamInterceptor``
- ``StreamInterceptorFactory``
- ``NetworkStreamError``
- ``ServerSentEvent``
- ``ServerSentEventParser``
- ``ServerSentEventSequence``
- ``LineSplitter``
- ``LineSequence``
- ``JSONLinesSequence``
