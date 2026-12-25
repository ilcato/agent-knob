// The bridge without an interface, to test the core on macOS and on Linux.
//
//   AGENT_KNOB_CONFIG=<file> KNOB_PORT=<port> agent-knob-bridge [--demo | --codex --claude]
//
// The configuration must always be given: on macOS the real one belongs to the app. Programs without credentials
// are connected only on request: `--codex` opens the Codex service that is in CODEX_HOME, `--claude` follows the
// Claude Code sessions that are in CLAUDE_CONFIG_DIR. The hook must already be there: `--print-claude-hook` shows
// what to add.
import AgentKnobCore
import ClaudeHook
import Foundation

let environment = ProcessInfo.processInfo.environment
let log: Log = { FileHandle.standardError.write(Data("\($0)\n".utf8)) }

guard let config = environment["AGENT_KNOB_CONFIG"] else {
    log("Set the configuration file with AGENT_KNOB_CONFIG.")
    exit(1)
}
let store = FileConfigStore(url: URL(filePath: config))
let connections = TemporaryConnections(Set(["codex", "claude"].filter { CommandLine.arguments.contains("--\($0)") }))
let claude = ClaudeSource(
    hook: URL(filePath: CommandLine.arguments[0]).deletingLastPathComponent().appending(path: ClaudeHook.programName).path,
    socket: URL(filePath: config).deletingLastPathComponent().appending(path: "claude/hook.sock").path,
    connections: connections, log: log)
if CommandLine.arguments.contains("--print-claude-hook") {
    print("{\(claude.settingsChange?.text ?? "")}")
    exit(0)
}
let sources: [any AgentSource] =
    if CommandLine.arguments.contains("--demo") {
        [DemoSource(interval: .seconds(environment["KNOB_DEMO_SECONDS"].flatMap(Double.init) ?? 8))]
    } else {
        [
            T3Source(store: store, url: environment["T3_URL"] ?? T3Source.defaultURL, log: log),
            CodexSource(connections: connections, log: log),
            claude,
        ]
    }
let port = environment["KNOB_PORT"].flatMap(Int.init) ?? KnobBridge.defaultPort
do {
    try await KnobBridge(store: store, port: port, sources: sources, log: log).run()
} catch {
    log("The bridge closed: \(error)")
    exit(1)
}
