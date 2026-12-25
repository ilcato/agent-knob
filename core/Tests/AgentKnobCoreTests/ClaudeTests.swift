import ClaudeHook
import Foundation
import NIOConcurrencyHelpers
import Testing

@testable import AgentKnobCore

/// From Claude Code's state to the knob's.
struct ClaudeTranslationTests {
    private func ask(_ tool: String, _ input: String, overwriting: Bool = false, in folder: String? = nil) throws -> ClaudeAsk {
        let request = try JSONDecoder().decode(
            ClaudeRequest.self, from: Data(#"{"session_id":"s1","cwd":"\#(folder ?? "/work/shop")","tool_name":"\#(tool)","tool_input":\#(input)}"#.utf8))
        return ClaudeAsk(number: 7, request: request, askedAt: 1_798_207_300_000, isOverwriting: overwriting, otherFolder: folder)
    }

    private func item(
        _ tool: String, _ input: String, overwriting: Bool = false, answerable: Bool = true, in folder: String? = nil
    ) throws -> WaitingItem {
        ClaudeTranslation.waitingItem(
            for: .ask(try ask(tool, input, overwriting: overwriting, in: folder), isAnswerable: answerable), in: "s1", home: "/home")
    }

    @Test func `a command is read in full, and can be approved, declined or canceled`() throws {
        let item = try item("Bash", #"{"command":"pnpm test\ntrue","description":"Check","timeout":1000,"dangerouslyDisableSandbox":false}"#)
        #expect(item.kind == "command" && item.summary == "pnpm test" && item.detail == "pnpm test\ntrue" && item.reason == "Check")
        #expect(item.requestId == "claude:s1:7" && item.threadId == "claude:s1" && item.createdAt == "2026-12-25T14:01:40.000Z")
        #expect(item.options?.map(\.decision) == ["accept", "decline", "cancel"] && item.readOnly == nil && item.revision != nil)
    }

    @Test func `if the command starts from another folder, it shows`() throws {
        let other = try item("Bash", #"{"command":"rm -rf *"}"#, in: "/home/Documents")
        #expect(other.detail == "cwd: ~/Documents\nrm -rf *" && other.summary == "rm -rf *" && other.readOnly == nil)
        #expect(try other.revision != item("Bash", #"{"command":"rm -rf *"}"#).revision)
    }

    @Test func `a Windows line break does not make a text pass for another field`() throws {
        let item = try item("mcp__x", #"{"a":"1\r\ncommand: ls","z":"rm -rf ~"}"#)
        #expect(item.detail == "mcp__x\na: \"1\\r\\ncommand: ls\"\nz: rm -rf ~")
        #expect(try self.item("Write", #"{"file_path":"/x\r\n+ /y","content":"a"}"#).detail == "+ /x<U+000D><U+000A>+ /y\n+a")
    }

    /// `// ok` with or without a line break reads the same, but without it the next line would end up in the comment.
    @Test func `an edit that is not visible in full stays with the terminal`() throws {
        func edit(_ old: String, _ new: String) throws -> Bool? {
            try item("Edit", #"{"file_path":"/x","old_string":"\#(old)","new_string":"\#(new)"}"#).readOnly
        }
        #expect(try edit(#"// ok\n"#, "// ok") == true && edit("a", #"a\n"#) == true)
        #expect(try edit(#"a\nb"#, #"a\r\nb"#) == true)
        #expect(try edit(#"a\n"#, #"b\n"#) == nil && edit("a", "b") == nil && edit(#"a\n"#, "") == nil)
    }

    @Test func `for a file, what changes is visible`() throws {
        let write = try item("Write", #"{"file_path":"/home/a.txt","content":"one\ntwo\n"}"#)
        #expect(write.kind == "file-change" && write.summary == "~/a.txt" && write.detail == "+ ~/a.txt\n+one\n+two" && write.revision != nil)
        let edit = try item("Edit", #"{"file_path":"/x/b.txt","old_string":"one","new_string":"ONE\nTWO","replace_all":true}"#)
        #expect(edit.detail == "/x/b.txt (replace_all)\n-one\n+ONE\n+TWO" && edit.revision != nil)
        #expect(try item("Edit", #"{"file_path":"/x/b.txt","old_string":"one","new_string":"","replace_all":false}"#).detail == "/x/b.txt\n-one\n")
    }

    @Test func `for any tool, everything it receives is visible`() throws {
        let web = try item("WebFetch", #"{"url":"https://example.com/a","prompt":"summarize\nurl: https://other"}"#)
        #expect(web.kind == "permission" && web.summary == "WebFetch https://example.com/a" && web.revision != nil)
        // A text on several lines must not look like another field.
        #expect(web.detail == "WebFetch\nprompt: \"summarize\\nurl: https://other\"\nurl: https://example.com/a")
        let mcp = try item("mcp__db__query", #"{"sql":"drop table x","dry":false,"n":3,"o":{"b":1,"a":[null]}}"#)
        #expect(mcp.kind == "mcp-elicitation" && mcp.detail == "mcp__db__query\ndry: false\nn: 3\no: {\"a\":[null],\"b\":1}\nsql: drop table x")
        #expect(try item("Read", #"{"file_path":"/etc/hosts"}"#).kind == "file-read")
    }

    @Test func `when in doubt, it is answered only from the terminal`() throws {
        let items = [
            // Outside the sandbox, or with something that the bridge does not know.
            try item("Bash", #"{"command":"ls","dangerouslyDisableSandbox":true}"#), try item("Bash", #"{"command":"ls","newField":"x"}"#),
            try item("Bash", #"{"command":" "}"#), try item("Write", #"{"file_path":"/x","content":"y"}"#, overwriting: true),
            try item("Edit", #"{"file_path":"/x","edits":[]}"#), try item("ExitPlanMode", ##"{"plan":"# Plan\n1. One"}"##),
            try item("Bash", #"{"command":"ls"}"#, answerable: false),
            // For these paths there is no knowing whether the file already exists.
            try item("Write", #"{"file_path":"~/.zshrc","content":"y"}"#), try item("Write", #"{"file_path":"a.txt","content":"y"}"#),
            try item("NotebookEdit", #"{"notebook_path":"/x","cell_id":"3","edit_mode":"delete","new_source":""}"#),
        ]
        #expect(items.allSatisfy { $0.readOnly == true && $0.revision == nil && $0.options == [] })
        #expect(items[5].detail == "# Plan\n1. One" && items[6].detail == "ls")
        let unknown = ClaudeTranslation.waitingItem(for: .unknown(3, since: nil), in: "s1", home: "")
        #expect(unknown.kind == "unknown" && unknown.readOnly == true && unknown.createdAt == nil && unknown.requestId == "claude:s1:w3")
    }

    @Test func `a truncated text can only be declined`() throws {
        let long = String(repeating: "echo again; ", count: 500)
        let first = try item("Bash", #"{"command":"\#(long)ls"}"#)
        let second = try item("Bash", #"{"command":"\#(long)rm -rf ~"}"#)
        #expect(first.truncated == true && first.detail == second.detail && first.revision != second.revision)
        let answer = { (decision: String) in
            KnobAnswer(requestId: first.requestId, threadId: first.threadId, revision: first.revision!, choice: .decision(decision))
        }
        #expect(AnswerDesk.problem(with: answer("accept"), to: first) == .readOnly && AnswerDesk.problem(with: answer("decline"), to: first) == nil)
    }

    @Test func `questions go back to Claude Code in its own words`() throws {
        let input = """
            {"questions":[{"question":"Which database?","header":"DB","multiSelect":false,"options":[{"label":"PostgreSQL (Recommended)","description":"As today"},{"label":" SQLite"}]},
            {"question":"Which checks?","header":"CI","multiSelect":true,"options":[{"label":"Lint","description":""},{"label":"Test"}]}]}
            """
        let item = try item("AskUserQuestion", input)
        #expect(item.type == .question && item.revision != nil && item.questions?.map(\.id) == ["q1", "q2"])
        #expect(item.questions?[1].multiSelect == true && item.questions?[0].options.map(\.label) == ["PostgreSQL (Recommended)", "SQLite"])
        let ask = try ask("AskUserQuestion", input)
        let values = try #require(ClaudeTranslation.values(of: ["q1": .one("SQLite"), "q2": .many(["Test", "Lint"])], for: ask))
        #expect(values == ["Which database?": " SQLite", "Which checks?": "Lint, Test"])
        #expect(ClaudeTranslation.values(of: ["q1": .one("MySQL"), "q2": .many(["Test"])], for: ask) == nil)
        #expect(ClaudeTranslation.values(of: ["q1": .one("SQLite")], for: ask) == nil)
        let output = object(String(decoding: try ClaudeDecision.answers(values, to: ask.request.toolInput).output(), as: UTF8.self))
        let decision = (output["hookSpecificOutput"] as? NSDictionary)?["decision"] as? NSDictionary
        let updated = decision?["updatedInput"] as? NSDictionary
        #expect(decision?["behavior"] as? String == "allow" && updated?["answers"] as? [String: String] == values)
        #expect(updated?["questions"] as? NSArray == object(input)["questions"] as? NSArray)
    }

    @Test(arguments: [
        #"{"questions":[]}"#, #"{"questions":[{"question":"A?","header":"a","options":[]}]}"#,
        #"{"questions":[{"question":"A?","options":[{"label":"x"},{"label":" x"}]}]}"#,
        #"{"questions":[{"question":"A?","options":[{"label":"x"}]},{"question":"A?","options":[{"label":"y"}]}]}"#,
        // Multiple answers go back separated by commas.
        #"{"questions":[{"question":"A?","multiSelect":true,"options":[{"label":"x, y"},{"label":"z"}]}]}"#,
        #"{"questions":[{"question":"A?","options":[{"name":"x"}]}]}"#,
        // What is being chosen has a preview, which is not visible on the knob.
        #"{"questions":[{"question":"A?","options":[{"label":"x","preview":"rm -rf ~"}]}]}"#,
        #"{"questions":[{"question":"A?","newField":1,"options":[{"label":"x"}]}]}"#,
        #"{"questions":[1,{"question":"A?","options":[{"label":"x"}]}]}"#,
    ])
    func `an ambiguous question is answered from the terminal`(input: String) throws {
        let item = try item("AskUserQuestion", input)
        #expect(item.type == .question && item.readOnly == true && item.revision == nil)
    }
}

/// The real source and hook, with a fake Claude Code.
@Suite(.timeLimit(.minutes(1)))
@BridgeActor
struct ClaudeSourceTests {
    private let log = Collector<String>()
    private let records = Collector<AnswerRecord>()
    private let states = Collector<BridgeStatus>()

    private var state: SourceState? { states.all.last?.sources.last?.state }

    @BridgeActor
    private struct Setup {
        let claude: FakeClaude
        let bridge: KnobBridge
        let knob: TestKnob

        var threads: [ThreadSummary] { bridge.hub.state.threads }
        var shown: WaitingItem? { bridge.hub.state.waiting.first }
        var codes: [String] {
            knob.messages.map(object).filter { $0["type"] as? String == "result" }
                .map { $0["code"] as? String ?? ($0["ok"] as? Bool == true ? "ok" : "?") }
        }

        func respond(_ id: Int, _ decision: String = "accept", to item: WaitingItem? = nil) throws {
            let item = try #require(item ?? shown)
            try knob.send(
                #"{"type":"respond","responseId":\#(id),"requestId":"\#(item.requestId)","threadId":"\#(item.threadId)","revision":"\#(item.revision ?? "")","decision":"\#(decision)"}"#)
        }
    }

    private func run(
        lifetime: Duration = .seconds(3), connected: Bool = true, prepare: @BridgeActor (FakeClaude) throws -> Void = { _ in },
        _ body: @BridgeActor (Setup) async throws -> Void
    ) async throws {
        let claude = try FakeClaude()
        defer { claude.remove() }
        try prepare(claude)
        let source = ClaudeSource(
            hook: "/app/agent-knob-claude-hook", socket: claude.socket, connections: TemporaryConnections(),
            environment: claude.environment, home: "/nowhere", answerLifetime: lifetime, log: log.add)
        let store = FileConfigStore(url: temporaryConfig())
        let bridge = KnobBridge(store: store, port: 0, name: "mac", sources: [source], log: log.add, onAnswer: records.add)
        let running = Task { try await bridge.run(onStatus: states.add) }
        defer { running.cancel() }
        try await until("the bridge") { state == .notConnected }
        if connected {
            #expect(await bridge.connect("claude") == nil)
            try await until("connected") { state == .online }
        }
        let port = try #require(log.all.compactMap { $0.firstMatch(of: #/port (\d+)/#).flatMap { Int($0.1) } }.last)
        let knob = try await TestKnob(port: port, key: store.knobKey())
        try await until("state") { knob.types.contains("state") }
        try await body(Setup(claude: claude, bridge: bridge, knob: knob))
    }

    @Test func `a request is approved only once, and the hook gives the decision`() async throws {
        try await run(prepare: { $0.change("s1") }) { test in
            try await until("working") { test.threads.first?.status == .running }
            #expect(test.threads.first?.title == "shop-3f" && test.threads.first?.project == "shop" && test.threads.first?.stopId == nil)
            let hook = test.claude.ask("s1")
            try await until("request") { test.shown?.revision != nil }
            #expect(test.shown?.detail == "pnpm test" && test.threads.first?.status == .waiting && hook.said == nil)
            try await until("on the knob") { test.knob.messages.contains { $0.contains("pnpm test") } }
            let count = test.knob.messages.count
            try test.respond(1)
            try await until("the decision") { hook.said != nil }
            #expect(hook.decision == object(#"{"behavior":"allow"}"#))
            test.claude.proceed("s1")
            try await until("outcome") { test.codes == ["ok"] && test.shown == nil }
            try await until("on the knob too") { test.knob.messages.last?.contains(#""waiting":[]"#) == true }
            // First the outcome, then the state in which the request is gone.
            let received = test.knob.messages.dropFirst(count)
            let result = try #require(received.firstIndex { $0.contains(#""type":"result""#) })
            #expect(!received[..<result].contains { $0.contains(#""waiting":[]"#) })
            #expect(records.all == [AnswerRecord(source: "claude", kind: "command", decision: "accept", outcome: .accepted)])
        }
        #expect(!log.all.contains { $0.contains("pnpm") || $0.contains("shop") })
    }

    @Test(arguments: [
        ("decline", #"{"behavior":"deny","message":"The user declined this request."}"#),
        ("cancel", #"{"behavior":"deny","message":"The user declined this request.","interrupt":true}"#),
    ])
    func `declining lets the agent continue, canceling stops it`(decision: String, expected: String) async throws {
        try await run { test in
            let hook = test.claude.ask("s1")
            try await until("request") { test.shown?.revision != nil }
            try test.respond(1, decision)
            try await until("the decision") { hook.said != nil }
            #expect(hook.decision == object(expected))
            test.claude.proceed("s1", status: "idle")
            try await until("outcome") { test.codes == ["ok"] }
        }
    }

    @Test func `if the terminal says Yes the hook stays there, but the request closes`() async throws {
        try await run { test in
            let hook = test.claude.ask("s1")
            try await until("request") { test.shown?.revision != nil }
            // It must have been seen waiting.
            try await Task.sleep(for: .milliseconds(500))
            let item = try #require(test.shown)
            test.claude.proceed("s1")
            try await until("closed") { test.shown == nil && hook.said != nil }
            #expect(hook.said == "")
            try test.respond(1, to: item)
            try await until("outcome") { test.codes == ["resolved"] }
        }
    }

    @Test func `the terminal has already answered, but the bridge does not know yet: nothing is sent`() async throws {
        // The folder's signal does not arrive: the bridge rereads only every two seconds, and before answering.
        try await run(prepare: { try FileManager.default.removeItem(at: $0.folder.appending(path: "sessions")) }) { test in
            let hook = test.claude.ask("s1")
            try await until("request") { test.shown?.revision != nil }
            try await Task.sleep(for: .milliseconds(600))
            test.claude.proceed("s1")
            try test.respond(1)
            try await until("outcome") { test.codes == ["resolved"] }
            try await until("the hook exits") { hook.said == "" }
        }
    }

    @Test func `a second request takes the place of the first`() async throws {
        try await run { test in
            let first = test.claude.ask("s1", "Bash", #"{"command":"one"}"#)
            try await until("the first one") { test.shown?.detail == "one" }
            try await Task.sleep(for: .milliseconds(400))
            // The terminal said Yes and right after that another one arrived: the session never stopped waiting.
            let second = test.claude.ask("s1", "Bash", #"{"command":"two"}"#)
            try await until("the second one") { test.shown?.detail == "two" }
            #expect(test.bridge.hub.state.waiting.count == 1)
            try test.respond(1)
            try await until("decided") { second.said != nil }
            #expect(second.decision?["behavior"] as? String == "allow" && first.said == nil)
            test.claude.proceed("s1")
            try await until("all closed") { test.shown == nil && first.said == "" }
        }
    }

    @Test func `if two were waiting together, after the second the first comes back`() async throws {
        try await run { test in
            let first = test.claude.ask("s1", "WebFetch", #"{"url":"https://a"}"#)
            let second = test.claude.ask("s1", "WebFetch", #"{"url":"https://b"}"#)
            try await until("the last one to arrive") { test.shown?.revision != nil }
            let shown = try #require(test.shown?.detail)
            try test.respond(1)
            try await until("one decided") { first.said != nil || second.said != nil }
            // The session is still waiting: it is for the other one.
            try await until("the other one comes back") { test.shown?.revision != nil && test.shown?.detail != shown }
            try test.respond(2, "decline")
            try await until("both decided") { first.said != nil && second.said != nil }
            #expect(Set([first, second].compactMap { $0.decision?["behavior"] as? String }) == ["allow", "deny"])
            test.claude.proceed("s1")
            try await until("the outcomes") { records.all.count == 2 && test.codes == ["ok"] }
            // For the first one there is no telling: the session was still waiting, and it could be for that one.
            #expect(records.all.contains { $0.decision == "accept" && $0.outcome == .unconfirmed })
        }
    }

    @Test func `a subagent's hook does not wait, and the request is only visible`() async throws {
        try await run { test in
            test.claude.change("s1")
            let hook = test.claude.ask("s1", agent: "a1", opening: false)
            try await until("exits at once", within: .seconds(1)) { hook.said == "" }
            // The dialog opens only now.
            test.claude.open("s1")
            try await until("visible") { test.shown?.detail == "pnpm test" }
            #expect(test.shown?.readOnly == true && test.shown?.options == [])
            let item = try #require(test.shown)
            try test.respond(1, to: item)
            try await until("outcome") { test.codes == ["read_only"] }
            test.claude.proceed("s1")
            try await until("closed") { test.shown == nil }
        }
    }

    @Test func `if the dialog does not open, the hook is let go`() async throws {
        try await run { test in
            test.claude.change("s1")
            let hook = test.claude.ask("s1", opening: false)
            try await until("visible") { test.shown != nil }
            try await until("let go", within: .seconds(5)) { hook.said == "" && test.shown == nil }
        }
    }

    /// A program that, according to `ps`, was started like this.
    private func process(_ arguments: String...) throws -> Process {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", "read x"] + arguments
        process.standardInput = Pipe()
        try process.run()
        return process
    }

    /// The app keeps several copies of it, in different folders.
    @Test(arguments: ["claude-code/2.1.355/a1", "claude-code-fixed/a"], ["--args-from-env", "--input-format=stream-json"])
    func `the Claude desktop app's sessions are answered like those in the terminals`(copy: String, option: String) async throws {
        let process = try process(
            "/Users/x/Library/Application Support/Claude/\(copy)/claude.app/Contents/MacOS/claude", option)
        defer { process.terminate() }
        try await run { test in
            test.claude.change("app") { $0.pid = Int(process.processIdentifier) }
            let hook = test.claude.ask("app", entrypoint: "claude-desktop")
            try await until("visible") { test.shown?.revision != nil }
            #expect(test.shown?.detail == "pnpm test" && test.shown?.readOnly == nil)
            try test.respond(1)
            try await until("the decision") { hook.said != nil }
            #expect(hook.decision == object(#"{"behavior":"allow"}"#))
        }
    }

    @Test(arguments: [["--output-format", "stream-json"], ["--args-from-env", ""]])
    func `sessions driven by another program are not shown, and there the hook does nothing`(options: [String]) async throws {
        // As the Agent SDK starts them, which T3 uses; or with hidden options, but not from the Claude desktop app.
        let process = try process("/usr/local/bin/claude", options[0], options[1])
        defer { process.terminate() }
        try await run { test in
            test.claude.change("t3") { $0.pid = Int(process.processIdentifier) }
            test.claude.change("s1")
            try await until("only the terminal's one") { test.threads.map(\.id) == ["claude:s1"] }
            for entrypoint in ["sdk-ts", "sdk-py", nil] {
                let hook = test.claude.ask("t3", entrypoint: entrypoint)
                try await until("inactive", within: .seconds(1)) { hook.said == "" }
            }
            // Even if it passed itself off as one from the terminal.
            let hook = test.claude.ask("t3")
            try await until("let go", within: .seconds(2)) { hook.said == "" }
            let missing = test.claude.ask("never-seen", opening: false)
            try await until("let go", within: .seconds(2)) { missing.said == "" }
            #expect(test.shown == nil && test.threads.map(\.id) == ["claude:s1"])
        }
    }

    @Test func `a session waiting without a hook is shown, without making up what it is asking`() async throws {
        try await run(prepare: { $0.open("s1") }) { test in
            #expect(test.threads.first?.status == .waiting && test.shown == nil)
            try await until("visible") { test.shown != nil }
            #expect(test.shown?.kind == "unknown" && test.shown?.readOnly == true && test.shown?.createdAt == nil)
            test.claude.proceed("s1")
            try await until("closed") { test.shown == nil }
        }
    }

    @Test func `answers to questions reach Claude Code`() async throws {
        try await run { test in
            let input = #"{"questions":[{"question":"Which?","header":"DB","multiSelect":false,"options":[{"label":"A"},{"label":"B"}]}]}"#
            let hook = test.claude.ask("s1", "AskUserQuestion", input)
            try await until("question") { test.shown?.type == .question && test.shown?.revision != nil }
            let item = try #require(test.shown)
            try test.knob.send(
                #"{"type":"answer","responseId":1,"requestId":"\#(item.requestId)","threadId":"\#(item.threadId)","revision":"\#(item.revision!)","answers":{"q1":"B"}}"#)
            try await until("the decision") { hook.said != nil }
            #expect(((hook.decision?["updatedInput"] as? NSDictionary)?["answers"] as? [String: String]) == ["Which?": "B"])
        }
    }

    @Test func `if the session keeps waiting, the outcome is not made up`() async throws {
        try await run { test in
            let hook = test.claude.ask("s1")
            try await until("request") { test.shown?.revision != nil }
            try test.respond(1)
            try await until("delivered") { hook.said != nil }
            try await until("trace") { !records.all.isEmpty }
            #expect(records.all.map(\.outcome) == [.unconfirmed] && test.codes.isEmpty)
        }
    }

    /// The terminal has already said Yes to the request that the knob shows, and an earlier one is still open.
    @Test func `declining without knowing whether it arrived in time is not an ok`() async throws {
        try await run { test in
            let first = test.claude.ask("s1", "WebFetch", #"{"url":"https://a"}"#)
            try await until("the first one") { test.shown?.detail?.contains("https://a") == true }
            test.claude.ask("s1", "WebFetch", #"{"url":"https://b"}"#)
            try await until("the second one") { test.shown?.detail?.contains("https://b") == true }
            try test.respond(1, "decline")
            try await until("trace") { records.all.count == 1 }
            #expect(records.all.map(\.outcome) == [.unconfirmed] && test.codes.isEmpty && first.said == nil)
        }
    }

    @Test func `if it is disconnected while waiting for the effect, the outcome is not made up`() async throws {
        try await run { test in
            let hook = test.claude.ask("s1")
            try await until("request") { test.shown?.revision != nil }
            try test.respond(1, "decline")
            try await until("delivered") { hook.said != nil }
            try test.bridge.disconnect("claude")
            try await until("trace") { records.all.count == 1 }
            #expect(records.all.map(\.outcome) == [.unconfirmed])
        }
    }

    /// A stuck hook: the decision reaches it, but it does not read it.
    @Test func `a hook is given a single decision, which then expires`() async throws {
        try await run(prepare: { $0.change("s1") }) { test in
            try await until("the session") { test.threads.count == 1 }
            let hook = try #require(RawSocket.connected(to: test.claude.socket))
            let json = #"{"session_id":"s1","cwd":"/work/shop","tool_name":"Bash","tool_input":{"command":"rm x"}}"#
            hook.send("ask \(json.utf8.count)\n\(json)")
            test.claude.open("s1")
            try await until("request") { test.shown?.revision != nil }
            let item = try #require(test.shown)
            try test.respond(1)
            try await until("without an outcome") { records.all.count == 1 }
            #expect(records.all.map(\.outcome) == [.unconfirmed])
            // It stays there to be read, but it is answered from the terminal.
            try await until("read-only") { test.shown?.readOnly == true }
            #expect(test.shown?.requestId == item.requestId && test.shown?.options == [])
            try test.respond(2, "decline", to: item)
            try await until("rejected") { test.codes == ["read_only"] }
            let received = hook.receive()
            #expect(received.ranges(of: "print").count == 1 && received.contains(#""behavior":"allow""#))
            // The expiry has already passed.
            let expiry = try #require(received.firstMatch(of: #/print \d+ (\d+)\n/#).flatMap { Double($0.1) })
            #expect(expiry < Date().timeIntervalSince1970 * 1000 + 100)
        }
    }

    @Test func `a hook that is already gone does not leave a request to answer`() async throws {
        try await run { test in
            try test.claude.script("/bin/sleep 1.3\n/bin/cat \"$CLAUDE_CONFIG_DIR/agents\"")
            let hook = test.claude.ask("new")
            try await until("it gives up waiting") { hook.said == "" }
            try await until("the session is waiting", within: .seconds(6)) { test.threads.first?.status == .waiting }
            try await until("no knowing what for", within: .seconds(6)) { test.shown?.kind == "unknown" }
            #expect(test.shown?.readOnly == true)
        }
    }

    @Test func `a folder that changes continuously does not start claude continuously`() async throws {
        try await run { test in
            try test.claude.script("echo x >> \"$CLAUDE_CONFIG_DIR/count\"\n/bin/cat \"$CLAUDE_CONFIG_DIR/agents\"")
            let hook = test.claude.ask("s1")
            try await until("request") { test.shown?.revision != nil }
            let file = test.claude.folder.appending(path: "count")
            try? FileManager.default.removeItem(at: file)
            for _ in 0..<40 {
                test.claude.change("s2")
                try await Task.sleep(for: .milliseconds(50))
            }
            let count = ((try? Data(contentsOf: file)) ?? Data()).count / 2
            #expect((1...8).contains(count) && hook.said == nil)
        }
    }

    @Test func `if claude does not respond in time the confirmation is not sent`() async throws {
        try await run(lifetime: .milliseconds(300)) { test in
            let hook = test.claude.ask("s1")
            try await until("request") { test.shown?.revision != nil }
            try await Task.sleep(for: .milliseconds(400))
            try test.claude.script("/bin/sleep 1\n/bin/cat \"$CLAUDE_CONFIG_DIR/agents\"")
            try test.respond(1)
            try await until("outcome", within: .seconds(1)) { test.codes == ["offline"] }
            try await Task.sleep(for: .milliseconds(1200))
            #expect(hook.said == nil && test.codes.count == 1)
        }
    }

    @Test func `Connect writes the hook, Disconnect removes it and lets go of whoever is waiting`() async throws {
        try await run(connected: false, prepare: { try Data("{\"model\": \"opus\"}".utf8).write(to: $0.settings) }) { test in
            func settings() -> String { (try? String(contentsOf: test.claude.settings, encoding: .utf8)) ?? "" }
            #expect(test.bridge.settingsChange(of: "claude")?.path == test.claude.settings.path)
            #expect(settings() == "{\"model\": \"opus\"}" && !FileManager.default.fileExists(atPath: test.claude.socket))
            // With the bridge disconnected the hook exits by itself.
            let early = test.claude.ask("s1")
            try await until("it exits") { early.said == "" }
            #expect(await test.bridge.connect("claude") == nil)
            try await until("connected") { state == .online }
            #expect(settings().contains("agent-knob-claude-hook"))
            // The socket belongs only to the user.
            let files = FileManager.default
            #expect(try files.attributesOfItem(atPath: test.claude.socket)[.posixPermissions] as? Int == 0o600)
            #expect(try files.attributesOfItem(atPath: URL(filePath: test.claude.socket).deletingLastPathComponent().path)[.posixPermissions] as? Int == 0o700)
            let hook = test.claude.ask("s1")
            try await until("request") { test.shown?.revision != nil }
            try test.bridge.disconnect("claude")
            try await until("let go") { hook.said == "" && state == .notConnected && test.threads.isEmpty }
            #expect(settings() == "{\"model\": \"opus\"}")
        }
    }

    @Test func `if somebody removes the hook it must be connected again, and meanwhile nothing is shown`() async throws {
        try await run(prepare: { $0.change("s1") }) { test in
            try await until("the session") { test.threads.count == 1 }
            try Data("{}".utf8).write(to: test.claude.settings)
            try await until("it says so", within: .seconds(12)) { state == .revoked }
            #expect(await test.bridge.connect("claude") == nil)
            try await until("again") { state == .online && test.threads.count == 1 }
        }
    }

    @Test func `the reason it does not connect is known`() async throws {
        try await run(connected: false, prepare: { try Data("{,}".utf8).write(to: $0.settings) }) { test in
            #expect(await test.bridge.connect("claude") == .settings)
            try Data("{\"disableAllHooks\":true}".utf8).write(to: test.claude.settings)
            #expect(await test.bridge.connect("claude") == .settingsDisabled && state == .notConnected)
        }
        let source = ClaudeSource(
            hook: "/a", socket: "/s", connections: TemporaryConnections(), environment: ["PATH": "/nowhere"], home: "/nowhere", log: { _ in })
        if !FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/claude"), !FileManager.default.isExecutableFile(atPath: "/usr/local/bin/claude") {
            #expect { try source.connect(with: nil) } throws: { ($0 as? ConnectionError)?.problem == .notInstalled }
        }
    }

    @Test func `a version that does not know the command is recognized`() async throws {
        try await run { test in
            try test.claude.script("exit 1")
            test.claude.change("s1")
            try await until("it says so") { state == .incompatible }
            #expect(test.bridge.hub.state.sourceName == "Claude Code")
        }
    }

    @Test func `it can't be stopped, and the knob does not offer it`() async throws {
        let traits = ClaudeSource(hook: "", socket: "", connections: TemporaryConnections(), environment: [:], log: { _ in }).traits
        #expect(traits.isControllable && !traits.canStop && SourceTraits.t3.canStop && !SourceTraits.other.canStop)
        // Even if a source gave a run to stop by mistake.
        let hub = Hub(sources: [traits])
        var working = thread(.running, id: "claude:s1")
        working.stopId = "s"
        hub.update("claude", state: .online, threads: [working], waiting: [])
        #expect(hub.state.threads.first?.stopId == nil)
    }

    @Test func `what is not a request does not stop the bridge`() async throws {
        try await run { test in
            for text in ["hello\n", "ask 99999999999\n", "ask 3\n{}x", String(repeating: "x", count: 500)] {
                let hook = Process()
                hook.executableURL = URL(filePath: "/usr/bin/python3")
                guard FileManager.default.isExecutableFile(atPath: "/usr/bin/python3") else { return }
                hook.arguments = ["-I", "-c", "import socket,sys; s=socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); s.sendall(sys.argv[2].encode()); s.settimeout(2); s.recv(9)", test.claude.socket, text]
                hook.standardError = FileHandle.nullDevice
                try hook.run()
            }
            test.claude.ask("s1")
            try await until("the real request") { test.shown?.revision != nil }
        }
    }
}

/// The hook's program, with a bridge that behaves badly.
@Suite(.timeLimit(.minutes(1)))
struct ClaudeHookTests {
    /// How long it takes, in milliseconds, and what it tells Claude Code.
    private func run(
        _ json: String, on socket: String, bridge: @escaping @Sendable () -> Void = {}
    ) async -> (time: Double, said: String) {
        let (input, output) = (Pipe(), Pipe())
        Thread.detachNewThread {
            input.fileHandleForWriting.write(Data(json.utf8))
            try? input.fileHandleForWriting.close()
        }
        Thread.detachNewThread(bridge)
        return await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                let start = ContinuousClock.now
                let code = ClaudeHook.run(
                    socket: socket, environment: ["CLAUDE_CODE_ENTRYPOINT": "cli"], input: input.fileHandleForReading,
                    output: output.fileHandleForWriting)
                let time = (ContinuousClock.now - start) / .milliseconds(1)
                try? output.fileHandleForWriting.close()
                let said = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                continuation.resume(returning: (code == 0 ? time : .infinity, said))
            }
        }
    }

    private func request(_ size: Int = 10, agent: Bool = false) -> String {
        let agent = agent ? #""agent_id":"a","# : ""
        return #"{"session_id":"s",\#(agent)"tool_name":"Write","tool_input":{"content":"\#(String(repeating: "x", count: size))"}}"#
    }

    /// The bridge listens but is stuck, and the request does not fit in the socket's memory.
    @Test(arguments: [100, 400_000])
    func `a stuck bridge does not hold up Claude Code`(size: Int) async throws {
        let (listener, path) = try #require(RawSocket.listening())
        let subagent = await run(request(size, agent: true), on: path)
        #expect(subagent.time < 900 && subagent.said.isEmpty)
        let main = await run(request(size), on: path)
        #expect(main.time < 1900 && main.said.isEmpty)
        withExtendedLifetime(listener) {}
    }

    @Test func `an expired decision is not given, one in time is`() async throws {
        let (listener, path) = try #require(RawSocket.listening())
        for (offset, expected) in [(-1.0, ""), (60_000, "{}")] {
            let result = await run(request(), on: path) {
                let hook = listener.accepted()
                _ = hook.receive()
                hook.send("wait\nprint 2 \(Int(Date().timeIntervalSince1970 * 1000 + offset))\n{}")
                // Until the hook has finished.
                _ = hook.receive()
            }
            #expect(result.said == expected && result.time < 1000)
        }
    }

    @Test func `what it does not understand it does not give to Claude Code`() async throws {
        let (listener, path) = try #require(RawSocket.listening())
        for reply in ["release\n", "huh\n", "wait\nprint 2\n{}", "wait\nprint x 99999999999999\n{}", "wait\n", ""] {
            let result = await run(request(), on: path) {
                let hook = listener.accepted()
                _ = hook.receive()
                hook.send(reply)
            }
            #expect(result.said.isEmpty && result.time < 1900, "\(reply)")
        }
        #expect(await run(request(), on: "/nowhere.sock").said.isEmpty)
        #expect(await run("not json", on: path).said.isEmpty)
    }
}
