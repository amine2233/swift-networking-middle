# NetworkingMiddle examples

Two runnable examples of the same scenarios on two different HTTP engines. They live in a **separate
SwiftPM package** (`Examples/Package.swift`, which depends on the library with `.package(path: "..")`),
so `NetworkingMiddle` itself has **no** dependency on AsyncHTTPClient.

| Executable | Engine | Contracts implementation |
| --- | --- | --- |
| `URLSessionExample` | `URLSession` | `NetworkingMiddleURLSession.URLSessionStreamingService` (+ `URLSession: NetworkService`) |
| `AsyncHTTPClientExample` | [AsyncHTTPClient](https://github.com/swift-server/async-http-client) | `AsyncHTTPClientService`, written in the example (`NetworkService` + `NetworkStreamingService`) |

```bash
cd Examples
swift run URLSessionExample
swift run AsyncHTTPClientExample
```

They call `httpbin.org` and `postman-echo.com` (public services), so they need network access. They
work on macOS and Linux (Swift 6).

## What they show

Both executables run the same scenarios, so you can diff them:

1. **Build a provider** with `NetworkProviderFactory.createStreaming`:
   - request modifiers (`bearerToken`, `header`): applied to regular **and** streamed requests,
   - an `Interceptor` (time logger): regular requests only,
   - a `StreamInterceptor` (logger): streamed requests only.
2. **GET** with query parameters, decoding the JSON response (the echoed headers prove the modifiers ran).
3. **POST** with an `Encodable` JSON body.
4. **Streaming**:
   - NDJSON → `response.jsonLines(of:)`,
   - Server-Sent Events → `response.serverSentEvents()`,
   - a rejected status (`503`) throws `NetworkStreamError.unacceptableStatusCode` *before* any body is streamed,
   - leaving the loop early cancels the network task.

## Example A: URLSession

`Sources/URLSessionExample/main.swift`. Nothing to write: `URLSession` already conforms to
`NetworkService`, and `URLSessionStreamingService()` (module `NetworkingMiddleURLSession`) implements the
streaming contract with a `URLSessionDataDelegate`, so it also works on Linux.

## Example B: AsyncHTTPClient

`Sources/AsyncHTTPClientExample/AsyncHTTPClientService.swift` is the interesting part: an adapter that
plugs another engine into the library by implementing two small protocols.

- `NetworkService.dataTask(request:completionHandler:)`: runs `client.execute(...)`, collects the body
  (bounded) and calls the completion handler with a `HTTPURLResponse`. The returned `NetworkTask` bridges
  `resume()` / `cancel()` to a Swift `Task`.
- `NetworkStreamingService.stream(request:)`: returns once `client.execute(...)` has the response head; the
  `response.body` `AsyncSequence<ByteBuffer>` is pumped into the library's `AsyncThrowingStream<Data, Error>`.
  Cancelling the consumer cancels the pumping task, which makes AsyncHTTPClient abort the request.

`StreamResponse.init(request:statusCode:headers:body:)` takes plain `String` headers, an adapter does not
need to import anything but `NetworkingMiddle`.

### Shutting down the `HTTPClient`

An `HTTPClient` must be shut down before it is deallocated, otherwise AsyncHTTPClient hits a
precondition. The adapter deliberately **does not own** the client (it can be shared with the rest of
the app); `main.swift` creates it, and `run()` shuts it down on both the success and the error path.
In a long-running app, shut it down where you tear the app down, or use `HTTPClient.shared`.

### Caveats

- AsyncHTTPClient's `timeout` is a deadline for the *whole* request, body included: the adapter uses a
  separate, long `streamTimeout` for streams.
- Like the URLSession adapter, the stream buffers unboundedly if the consumer is slower than the network.

## Notes

- The package identity of a local dependency is the name of its directory: `Examples/Package.swift`
  derives it from the checkout location, so it works whatever the clone is called.
- `Examples/` is not part of the root package: `swift build` / `swift test` at the repository root
  never build it.
