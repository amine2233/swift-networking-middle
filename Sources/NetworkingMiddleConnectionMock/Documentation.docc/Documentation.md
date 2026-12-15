# ``NetworkingMiddleConnectionMock``

<!--@START_MENU_TOKEN@-->Summary<!--@END_MENU_TOKEN@-->

## Overview

A connection-level test double for `NetworkService`. Register stubs, plug the mock into a regular
`NetworkProvider`, and test the whole pipeline without touching the network: modifiers, interceptors,
request building, decoding and error handling all run as in production.

Unlike the URLProtocol-based `NetworkingMiddleMocking` module, the mock answers the framework's own
`NetworkService` protocol. It works on every platform (including Linux), needs no URLSession
registration, and records every request for assertions.

## Topics

### Essentials

- ``MockNetworkService``
- ``MockResponse``
- ``MockRequestMatcher``
- ``MockNetworkServiceError``

### Connection

- ``MockConnectionCondition``
- ``MockConnectivityMonitor``

### Guides

- <doc:Usage>
