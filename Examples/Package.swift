// swift-tools-version: 6.0
import Foundation
import PackageDescription

// The identity of a local dependency is the (lowercased) name of its directory, which depends on how the
// repository was cloned ("swift-networking-middle", "my-fork"…). Derive it instead of hard-coding it.
let rootPackage = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .lastPathComponent
    .lowercased()

// A separate package on purpose: AsyncHTTPClient is only a dependency of the *examples*, the
// NetworkingMiddle library itself does not depend on it.
let package = Package(
    name: "NetworkingMiddleExamples",
    platforms: [.macOS(.v13)],
    dependencies: [
        // The library, from the parent directory.
        .package(path: ".."),
        .package(url: "https://github.com/swift-server/async-http-client.git", from: "1.25.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.70.0")
    ],
    targets: [
        // Example A: URLSession (NetworkingMiddleURLSession)
        .executableTarget(
            name: "URLSessionExample",
            dependencies: [
                .product(name: "NetworkingMiddle", package: rootPackage),
                .product(name: "NetworkingMiddleURLSession", package: rootPackage)
            ]
        ),
        // Example B: AsyncHTTPClient, with its own adapter implementing the library contracts
        .executableTarget(
            name: "AsyncHTTPClientExample",
            dependencies: [
                .product(name: "NetworkingMiddle", package: rootPackage),
                .product(name: "AsyncHTTPClient", package: "async-http-client"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOFoundationCompat", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio")
            ]
        )
    ]
)
