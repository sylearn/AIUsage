// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "QuotaBackend",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AgentTools", targets: ["AgentTools"]),
        .library(name: "QuotaBackend", targets: ["QuotaBackend"]),
        .library(name: "QuotaServerCore", targets: ["QuotaServerCore"]),
        .executable(name: "QuotaServer", targets: ["QuotaServer"])
    ],
    dependencies: [
        .package(url: "https://github.com/dduan/TOMLDecoder", exact: "0.4.5"),
        .package(url: "https://github.com/jpsim/Yams", exact: "6.4.1")
    ],
    targets: [
        .target(name: "AgentTools", dependencies: ["QuotaBackend", .product(name: "TOMLDecoder", package: "TOMLDecoder"), "Yams"]),
        .testTarget(name: "AgentToolsTests", dependencies: ["AgentTools"]),
        .target(
            name: "QuotaBackend",
            path: "Sources/QuotaBackend",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .target(
            name: "QuotaServerCore",
            dependencies: ["QuotaBackend"],
            path: "Sources/QuotaServer",
            exclude: ["main.swift"]
        ),
        .executableTarget(
            name: "QuotaServer",
            dependencies: ["QuotaBackend", "QuotaServerCore"],
            path: "Sources/QuotaServer",
            exclude: [
                "QuotaHTTPServer.swift",
                "QuotaHTTPServer+ClaudeProxy.swift",
                "QuotaHTTPServer+Admin.swift",
                "QuotaHTTPServer+CodexProxy.swift",
                "QuotaHTTPServer+CodexWebSocket.swift",
                "QuotaHTTPServer+OpenCodeProxy.swift",
                "QuotaHTTPServer+Passthrough.swift",
                "QuotaHTTPServer+TLS.swift",
                "QuotaWebSocket.swift",
                "ParentWatchdog.swift",
            ],
            sources: ["main.swift"]
        ),
        .testTarget(
            name: "QuotaBackendTests",
            dependencies: ["QuotaBackend", "QuotaServerCore"],
            path: "Tests/QuotaBackendTests",
            resources: [.copy("Fixtures")]
        )
    ]
)
