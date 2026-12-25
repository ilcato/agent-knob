// swift-tools-version:6.2
import PackageDescription

// The core of the bridge. It runs on macOS and on Linux: no Apple-only frameworks.
let package = Package(
    name: "agent-knob-core",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "AgentKnobCore", targets: ["AgentKnobCore"]),
        .library(name: "ClaudeHook", targets: ["ClaudeHook"]),
        .executable(name: "agent-knob-bridge", targets: ["agent-knob-bridge"]),
        .executable(name: "agent-knob-claude-hook", targets: ["agent-knob-claude-hook"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.106.1"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.39.1"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "5.4.0"),
        .package(url: "https://github.com/apple/swift-collections.git", from: "1.7.8"),
    ],
    targets: [
        // What Claude Code runs when it asks for a permission. It is small on purpose: it starts at every
        // request.
        .target(name: "ClaudeHook"),
        .executableTarget(name: "agent-knob-claude-hook", dependencies: ["ClaudeHook"]),
        .target(
            name: "AgentKnobCore",
            dependencies: [
                "ClaudeHook",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOWebSocket", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "OrderedCollections", package: "swift-collections"),
            ]),
        .executableTarget(name: "agent-knob-bridge", dependencies: ["AgentKnobCore", "ClaudeHook"]),
        .testTarget(name: "AgentKnobCoreTests", dependencies: ["AgentKnobCore", "ClaudeHook"]),
    ]
)
