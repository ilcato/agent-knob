import ClaudeHook
import Foundation
import NIOConcurrencyHelpers

@testable import AgentKnobCore

/// A fake Claude Code: a `claude` command that gives the sessions like the real one (2.1.355), and the real hook,
/// which runs in here as if it had started it.
@BridgeActor
final class FakeClaude {
    struct Session {
        var id: String
        var status = "busy"
        var waitingFor: String?
        var name = "shop-3f"
        var pid = Int(getpid())
        var kind = "interactive"
    }

    let folder = URL.temporaryDirectory.appending(path: "ak-\(UUID().uuidString.prefix(8))")
    private var sessions: [Session] = []

    /// What the source needs to find it.
    nonisolated var environment: [String: String] { ["PATH": folder.path + ":/bin:/usr/bin", "CLAUDE_CONFIG_DIR": folder.path] }
    nonisolated var socket: String { folder.appending(path: "k/hook.sock").path }
    nonisolated var settings: URL { folder.appending(path: "settings.json") }

    init() throws {
        try FileManager.default.createDirectory(at: folder.appending(path: "sessions"), withIntermediateDirectories: true)
        try script("[ \"$*\" = \"agents --json --all\" ] || exit 9\n[ -z \"$CLAUDE_CODE_SESSION_ID\" ] || exit 8\n/bin/cat \"$CLAUDE_CONFIG_DIR/agents\"")
        write()
    }

    /// Changes what the command does.
    func script(_ body: String) throws {
        let file = folder.appending(path: "claude")
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }

    /// Changes a session, or creates it.
    func change(_ id: String, _ body: (inout Session) -> Void = { _ in }) {
        var session = sessions.first { $0.id == id } ?? Session(id: id)
        body(&session)
        sessions.removeAll { $0.id == id }
        sessions.append(session)
        write()
    }

    func close(_ id: String) {
        sessions.removeAll { $0.id == id }
        write()
    }

    private func write() {
        let list = sessions.map { session in
            let waiting = session.waitingFor.map { #","waitingFor":"\#($0)""# } ?? ""
            return #"{"pid":\#(session.pid),"cwd":"/work/shop","kind":"\#(session.kind)","startedAt":1798208875693,"sessionId":"\#(session.id)","name":"\#(session.name)","status":"\#(session.status)"\#(waiting)}"#
        }
        let stopped = #"{"id":"40c17643","cwd":"/x","kind":"background","startedAt":1,"sessionId":"finished","name":"hello","state":"stopped"}"#
        try? Data("[\((list + [stopped]).joined(separator: ","))]".utf8).write(to: folder.appending(path: "agents"), options: .atomic)
        try? Data("{}".utf8).write(to: folder.appending(path: "sessions/\(sessions.count).json"), options: .atomic)
    }

    /// A hook in progress.
    final class Hook: Sendable {
        /// What it told Claude Code; nil until it has finished.
        let output = NIOLockedValueBox<String?>(nil)
        private let input = Pipe()
        private let result = Pipe()

        fileprivate init(_ json: String, socket: String, entrypoint: String?) {
            let (input, result, output) = (input, result, output)
            input.fileHandleForWriting.write(Data(json.utf8))
            try? input.fileHandleForWriting.close()
            Thread.detachNewThread {
                _ = ClaudeHook.run(
                    socket: socket, environment: entrypoint.map { ["CLAUDE_CODE_ENTRYPOINT": $0] } ?? [:],
                    input: input.fileHandleForReading, output: result.fileHandleForWriting)
                try? result.fileHandleForWriting.close()
                let text = String(decoding: result.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                output.withLockedValue { $0 = text }
            }
        }

        var said: String? { output.withLockedValue { $0 } }
        var decision: NSDictionary? { (object(said ?? "")["hookSpecificOutput"] as? NSDictionary)?["decision"] as? NSDictionary }
    }

    /// A session asks: the hook starts, and the dialog opens.
    @discardableResult
    func ask(
        _ id: String, _ tool: String = "Bash", _ input: String = #"{"command":"pnpm test","description":"Test"}"#,
        agent: String? = nil, entrypoint: String? = "cli", opening: Bool = true
    ) -> Hook {
        let agent = agent.map { #""agent_id":"\#($0)","agent_type":"general-purpose","# } ?? ""
        let hook = Hook(
            #"{"session_id":"\#(id)","cwd":"/work/shop","permission_mode":"default",\#(agent)"hook_event_name":"PermissionRequest","tool_name":"\#(tool)","tool_input":\#(input),"permission_suggestions":[]}"#,
            socket: socket, entrypoint: entrypoint)
        if opening { open(id) }
        return hook
    }

    func open(_ id: String) {
        change(id) {
            $0.status = "waiting"
            $0.waitingFor = "permission prompt"
        }
    }

    /// The dialog closes, and the agent continues. If "Yes" was chosen in the terminal, the hook does not know.
    func proceed(_ id: String, status: String = "busy") {
        change(id) {
            $0.status = status
            $0.waitingFor = nil
        }
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}
