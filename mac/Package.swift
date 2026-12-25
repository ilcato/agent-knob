// swift-tools-version:6.2
import PackageDescription

// The menu bar app. mac/build.sh compiles it and creates the .app bundle.
let package = Package(
    name: "agent-knob-mac",
    platforms: [.macOS(.v15)],
    dependencies: [.package(path: "../core")],
    targets: [
        .target(
            name: "AgentKnobMac",
            dependencies: [
                .product(name: "AgentKnobCore", package: "core"), .product(name: "ClaudeHook", package: "core"),
            ],
            path: "Sources"),
        .executableTarget(name: "AgentKnob", dependencies: ["AgentKnobMac"], path: "App"),
        .executableTarget(
            name: "ClaudeHookTool", dependencies: [.product(name: "ClaudeHook", package: "core")], path: "Hook"),
        // The tests of mac/test.sh.
        .executableTarget(name: "AgentKnobTests", dependencies: ["AgentKnobMac"], path: "Tests"),
    ]
)
