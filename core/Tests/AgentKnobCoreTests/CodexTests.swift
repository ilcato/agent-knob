import Foundation
import Testing

@testable import AgentKnobCore

/// From Codex's state to the knob's.
struct CodexTranslationTests {
    private func ask(_ ask: FakeCodex.Ask, thread: String = "s1", at time: Double = 1_798_207_300_000) throws -> CodexAsk {
        let params = #"{"threadId":"\#(thread)","turnId":"t","itemId":"\#(ask.itemId)","startedAtMs":\#(time),\#(ask.fields)}"#
        return CodexAsk(
            id: .number(ask.id), kind: try #require(CodexAsk.Kind(method: ask.method)),
            details: try JSONDecoder().decode(CodexAsk.Details.self, from: Data(params.utf8)),
            changes: try ask.changes.map { try JSONDecoder().decode([CodexChange].self, from: Data($0.utf8)) })
    }

    private func item(_ ask: FakeCodex.Ask) throws -> WaitingItem {
        CodexTranslation.waitingItem(for: try self.ask(ask), in: thread("s1", .active(waits: true)), home: "/home")
    }

    private func thread(
        _ id: String, _ status: CodexThread.Status, name: String? = nil, preview: String? = "Prices", cwd: String = "/work/shop",
        parent: String? = nil, updated: Double = 0
    ) -> CodexThread {
        CodexThread(id: id, preview: preview, name: name, cwd: cwd, parentThreadId: parent, updatedAt: updated, status: status)
    }

    private func turn(_ status: String, error: String? = nil) -> CodexTurn {
        CodexTurn(
            id: "turn", status: status, error: error.map { .init(message: $0) }, startedAt: 1_798_207_266,
            completedAt: status == "inProgress" ? nil : 1_798_207_286, durationMs: 20_000,
            items: [CodexItem(type: "agentMessage", id: "m", text: "Done.\nAll good")])
    }

    @Test func `a command reads as it is in the terminal, with the decisions that Codex gives`() throws {
        let item = try item(.command("/bin/zsh -lc 'pnpm test\necho \"done\"'"))
        #expect(item.kind == "command" && item.summary == "pnpm test" && item.detail == "pnpm test\necho \"done\"")
        #expect(item.reason == "Check the fix" && item.requestId == "codex:s1:0" && item.threadId == "codex:s1")
        #expect(item.createdAt == "2026-12-25T14:01:40.000Z")
        #expect(item.readOnly == nil && item.revision != nil && item.truncated == nil)
        // From here on it would approve every `pnpm test` by itself: it must be said, and it takes the long press.
        #expect(item.options == [.init(decision: "accept"), .init(decision: "acceptAlways", warning: "pnpm test"), .init(decision: "cancel")])
    }

    @Test(arguments: [
        ("/bin/zsh -lc 'ls -l'", "ls -l"), ("/bin/bash -c \"echo \\\"a\\\" \\n\"", "echo \"a\" \\n"),
        ("/bin/zsh -lc 'echo '\\''hello'\\'''", "echo 'hello'"), ("/bin/zsh -lc ls", "ls"),
        // When in doubt nothing is removed.
        ("/tmp/zsh -lc 'rm -rf x'", "/tmp/zsh -lc 'rm -rf x'"), ("/bin/zsh -lc 'ls' extra", "/bin/zsh -lc 'ls' extra"),
        ("/bin/zsh -x 'ls'", "/bin/zsh -x 'ls'"), ("/bin/zsh -lc 'ls", "/bin/zsh -lc 'ls"),
        ("/bin/zsh -lc ''", "/bin/zsh -lc ''"), ("git status", "git status"),
    ])
    func `the shell that runs the command is removed only if it is the system one`(command: String, shown: String) {
        #expect(Texts.script(of: command) == shown)
    }

    @Test func `if the command starts from another folder, it shows`() throws {
        let other = try item(.command("/bin/zsh -lc 'rm -rf *'", in: "/home/Documents"))
        #expect(other.detail == "cwd: ~/Documents\nrm -rf *" && other.summary == "rm -rf *" && other.readOnly == nil)
        #expect(try other.revision != item(.command("/bin/zsh -lc 'rm -rf *'")).revision)
        #expect(try item(.command("ls", in: "/home/a\\r\\nls")).detail == "cwd: ~/a<U+000D><U+000A>ls\nls")
        // If there is no knowing where, it is not approved.
        #expect(try item(.command(in: nil)).readOnly == true)
    }

    @Test func `for a file change, every file can be read with what changes`() throws {
        let changes = """
            [{"path":"/home/a.txt","kind":{"type":"add"},"diff":"one\\ntwo\\n"},{"path":"/x/b.txt","kind":{"type":"delete"},"diff":"three\\n"},
            {"path":"/x/c.txt","kind":{"type":"update","move_path":"/x/d.txt"},"diff":"@@ -1 +1 @@\\n-before\\n+after\\n"},
            {"path":"/x/e\\r\\n+fake","kind":{"type":"add"},"diff":"y"}]
            """
        let item = try item(.edit(changes))
        #expect(item.kind == "file-change" && item.summary?.hasPrefix("~/a.txt, /x/b.txt, /x/c.txt") == true)
        #expect(item.detail == """
            + ~/a.txt
            +one
            +two

            - /x/b.txt
            -three

            /x/c.txt → /x/d.txt
            @@ -1 +1 @@
            -before
            +after


            + /x/e<U+000D><U+000A>+fake
            +y
            """)
        #expect(item.options?.map(\.decision) == ["accept", "acceptForSession", "cancel"] && item.revision != nil)
    }

    @Test func `when in doubt, it is answered only from the computer`() throws {
        var unseen = FakeCodex.Ask.edit()
        unseen.changes = nil
        var secret = FakeCodex.Ask.question.replacing(#""isSecret":false"#, with: #""isSecret":true"#)
        let asks: [FakeCodex.Ask] = [
            // Together with the command something else would be granted, which is not visible on the knob.
            .command(more: #","networkApprovalContext":{"host":"example.com","protocol":"https"}"#),
            .command(more: #","additionalPermissions":{"network":{"enabled":true},"fileSystem":null}"#),
            .command("  "), .command(decisions: "[]"), .command(decisions: #"[{"applyNetworkPolicyAmendment":{}},"newOne"]"#),
            unseen, .edit("[]"), .edit(root: #""/""#), .question(secret), .question("[]"),
            .question(#"[{"id":"a","header":"A","question":"?","options":null}]"#),
            .question(#"[{"id":"a","header":"A","question":"?","options":[{"label":"Yes"},{"label":" Yes"}]}]"#),
            .init(id: 0, method: "item/permissions/requestApproval", fields: #""reason":"Needs the network","permissions":{}"#, itemId: "p"),
            .init(id: 0, method: "mcpServer/elicitation/request", fields: #""serverName":"db","message":"Delete the table?""#, itemId: "p"),
        ]
        for ask in asks {
            let item = try item(ask)
            #expect(item.readOnly == true && item.revision == nil, "\(ask.fields)")
        }
        for (field, value) in [("kind\":\"command", "kind\":\"writeStdin"), ("environmentId\":\"local", "environmentId\":\"server")] {
            var ask = FakeCodex.Ask.command()
            ask.fields = ask.fields.replacing(field, with: value)
            #expect(try item(ask).readOnly == true)
        }
        secret = ""
        #expect(try item(asks[12]).reason == "Needs the network" && item(asks[13]).detail == "Delete the table?")
        // What is not known does not become a request.
        #expect(CodexAsk.Kind(method: "item/tool/call") == nil && CodexAsk.Kind(method: "account/chatgptAuthTokens/refresh") == nil)
    }

    @Test func `a rule that can't be read in full stays on the computer`() throws {
        for prefix in [#"["a","\#(String(repeating: "x", count: 200))"]"#, #"["a\nb"]"#, "[]"] {
            let item = try item(.command(decisions: #"["accept",{"acceptWithExecpolicyAmendment":{"execpolicy_amendment":\#(prefix)}},"cancel"]"#))
            #expect(item.options?.map(\.decision) == ["accept", "cancel"] && item.revision != nil)
        }
        let quoted = try item(.command(decisions: #"[{"acceptWithExecpolicyAmendment":{"execpolicy_amendment":["git","commit","-m","two words"]}}]"#))
        #expect(quoted.options?.first?.warning == "git commit -m 'two words'")
    }

    @Test func `a truncated text is reported, and the revision changes with the part that is not visible too`() throws {
        let long = String(repeating: "echo again; ", count: 500)
        let first = try item(.command(long + "ls"))
        let second = try item(.command(long + "rm -rf ~"))
        #expect(first.truncated == true && first.detail == second.detail && first.revision != second.revision)
        let answer = { (decision: String) in
            KnobAnswer(requestId: first.requestId, threadId: "codex:s1", revision: first.revision!, choice: .decision(decision))
        }
        #expect(AnswerDesk.problem(with: answer("accept"), to: first) == .readOnly)
        #expect(AnswerDesk.problem(with: answer("cancel"), to: first) == nil)
        #expect(try item(.edit(#"[{"path":"/x","kind":{"type":"add"},"diff":"\#(long)"}]"#)).truncated == true)
        #expect(try item(.question(#"[{"id":"a","header":"A","question":"?","options":[{"label":"\#(long)"}]}]"#)).truncated == true)
    }

    @Test func `a question is answered with Codex's labels`() throws {
        let ask = try ask(.question())
        let item = CodexTranslation.waitingItem(for: ask, in: thread("s1", .active(waits: true)), home: "")
        let question = try #require(item.questions?.first)
        #expect(question.id == "q1" && question.question == "Which database?" && question.allowCustomAnswer == true)
        #expect(question.options.map(\.label) == ["PostgreSQL (Recommended)", "SQLite"] && item.revision != nil)
        #expect(CodexTranslation.values(of: ["q1": .one("SQLite")], for: ask) == ["db": [" SQLite "]])
        #expect(CodexTranslation.values(of: ["q1": .one("MySQL")], for: ask) == nil)
        #expect(try object(json(CodexAnswer.answers(["db": ["SQLite"]], to: ask))) == object(#"{"id":0,"result":{"answers":{"db":{"answers":["SQLite"]}}}}"#))
    }

    @Test func `a decision goes back to Codex as it was`() throws {
        let ask = try ask(.command())
        let decisions = CodexTranslation.decisions(for: ask).map(\.decision)
        #expect(try decisions.map { try object(json(CodexAnswer.decision($0, to: ask))) } == [
            object(#"{"id":0,"result":{"decision":"accept"}}"#),
            object(#"{"id":0,"result":{"decision":{"acceptWithExecpolicyAmendment":{"execpolicy_amendment":["pnpm","test"]}}}}"#),
            object(#"{"id":0,"result":{"decision":"cancel"}}"#),
        ])
        #expect(try JSONDecoder().decode(CodexRequestId.self, from: Data(#""x-7""#.utf8)) == .text("x-7"))
    }

    @Test func `the state of a session`() {
        func shown(_ status: CodexThread.Status, _ turn: CodexTurn?, unread: Bool = false, stopping: String? = nil) -> ThreadSummary? {
            CodexTranslation.translate(
                threads: ["s1": thread("s1", status)], turns: turn.map { ["s1": $0] } ?? [:], unread: unread ? ["s1"] : [],
                asks: [], stopping: stopping.map { ["s1": $0] } ?? [:]
            ).threads.first
        }
        let running = shown(.active(waits: false), turn("inProgress"))
        #expect(running?.status == .running && running?.since == "2026-12-25T14:01:06.000Z")
        #expect(running?.stopId == CodexTranslation.stopId(of: "turn") && running?.provider == "codex" && running?.project == "shop")
        #expect(shown(.active(waits: false), turn("inProgress"), stopping: "turn")?.stopId == nil)
        // The new run is not known yet: there is none that can be stopped.
        #expect(shown(.active(waits: false), turn("completed"))?.stopId == nil)
        let waiting = shown(.active(waits: true), turn("inProgress"))
        #expect(waiting?.status == .waiting && waiting?.stopId == nil)
        let done = shown(.idle, turn("completed"), unread: true)
        #expect(done?.status == .done && done?.unread == true && done?.durationMs == 20_000 && done?.lastMessage == "Done. All good")
        #expect(shown(.idle, turn("completed"))?.unread == nil)
        #expect(shown(.idle, turn("interrupted"))?.status == .idle && shown(.idle, nil)?.status == .idle)
        let failed = shown(.idle, turn("failed", error: "Limit reached"), unread: true)
        #expect(failed?.status == .error && failed?.statusDetail == "Limit reached")
        #expect(shown(.idle, turn("failed", error: "Limit reached"))?.status == .idle)
        #expect(shown(.systemError, turn("failed", error: "Failure"))?.status == .error)
    }

    @Test func `a session just opened is not shown, a subagent asks in the session that started it`() throws {
        let threads = [
            "empty": thread("empty", .idle, preview: ""), "home": thread("home", .idle, name: "Named", cwd: "/home", updated: 5),
            "parent": thread("parent", .active(waits: false), updated: 9), "child": thread("child", .active(waits: true), parent: "parent"),
            "grandchild": thread("grandchild", .active(waits: true), parent: "child"),
            "orphan": thread("orphan", .active(waits: false), preview: "", parent: "elsewhere"),
        ]
        let late = try ask(.command(id: 1), thread: "grandchild", at: 1_798_207_400_000)
        let early = try ask(.command(id: 2), thread: "child")
        let shown = CodexTranslation.translate(threads: threads, turns: [:], unread: [], asks: [late, early], home: "/home")
        #expect(shown.threads.map(\.id) == ["codex:parent", "codex:orphan", "codex:home"])
        #expect(shown.threads.map(\.status) == [.waiting, .running, .idle] && shown.threads[0].since == "2026-12-25T14:01:40.000Z")
        #expect(shown.threads[2].title == "Named" && shown.threads[2].project == "~")
        #expect(shown.waiting.map(\.requestId) == ["codex:child:2", "codex:grandchild:1"])
        #expect(shown.waiting.allSatisfy { $0.threadId == "codex:parent" })
    }
}

/// The real source, with the fake service.
@Suite(.timeLimit(.minutes(1)))
@BridgeActor
struct CodexSourceTests {
    private let log = Collector<String>()
    private let records = Collector<AnswerRecord>()
    private let states = Collector<BridgeStatus>()

    private var state: SourceState? { states.all.last?.sources.last?.state }

    @BridgeActor
    private struct Setup {
        let codex: FakeCodex
        let source: CodexSource
        let bridge: KnobBridge
        let knob: TestKnob

        var threads: [ThreadSummary] { bridge.hub.state.threads }
        var shown: WaitingItem? { bridge.hub.state.waiting.first }
        var results: [NSDictionary] { knob.messages.map(object).filter { $0["type"] as? String == "result" } }
        var codes: [String] { results.map { $0["code"] as? String ?? ($0["ok"] as? Bool == true ? "ok" : "?") } }

        func respond(_ id: Int, _ decision: String = "accept", to item: WaitingItem? = nil) throws {
            let item = try #require(item ?? shown)
            try knob.send(
                #"{"type":"respond","responseId":\#(id),"requestId":"\#(item.requestId)","threadId":"\#(item.threadId)","revision":"\#(item.revision ?? "")","decision":"\#(decision)"}"#)
        }

        func stop(_ id: Int, _ stopId: String? = nil) throws {
            let stopId = try #require(stopId ?? threads.first?.stopId)
            try knob.send(#"{"type":"stop","responseId":\#(id),"threadId":"codex:s1","stopId":"\#(stopId)"}"#)
        }
    }

    /// A bridge with Codex connected and a knob.
    private func run(
        lifetime: Duration = .seconds(3), listening: Bool = true, connected: Bool = true,
        prepare: (FakeCodex) -> Void = { _ in }, _ body: @BridgeActor (Setup) async throws -> Void
    ) async throws {
        let codex = try await FakeCodex(listening: listening)
        defer { codex.close() }
        prepare(codex)
        let source = CodexSource(
            socket: codex.socket, connections: TemporaryConnections(connected ? ["codex"] : []), answerLifetime: lifetime, log: log.add)
        let store = FileConfigStore(url: temporaryConfig())
        let bridge = KnobBridge(
            store: store, port: 0, name: "mac", sources: [source], log: log.add, onAnswer: records.add)
        let running = Task { try await bridge.run(onStatus: states.add) }
        defer { running.cancel() }
        try await until("the bridge") { log.all.contains { $0.contains("listening") } }
        if listening, connected { try await until("connected") { state == .online || state == .incompatible } }
        let port = try #require(log.all.compactMap { $0.firstMatch(of: #/port (\d+)/#).flatMap { Int($0.1) } }.last)
        let knob = try await TestKnob(port: port, key: store.knobKey())
        try await until("state") { knob.types.contains("state") }
        try await body(Setup(codex: codex, source: source, bridge: bridge, knob: knob))
        #expect(codex.problems.isEmpty, "Codex received what the bridge must not send")
    }

    @Test func `a request is approved only once, and then the session is left`() async throws {
        try await run { test in
            test.codex.work("s1")
            try await until("working") { test.threads.first?.status == .running }
            // Following it would keep it locked for the other programs.
            #expect(test.codex.followed.isEmpty)
            test.codex.ask("s1", .command())
            try await until("request") { test.shown?.revision != nil }
            #expect(test.codex.followed == ["s1"] && test.threads.first?.status == .waiting)
            try await until("on the knob") { test.knob.messages.contains { $0.contains(#""requestId":"codex:s1:0""#) } }
            try await Task.sleep(for: .milliseconds(50))
            let count = test.knob.messages.count
            try test.respond(1)
            try await until("gone") { test.shown == nil }
            let types = test.knob.messages.dropFirst(count).map(object).compactMap { $0["type"] as? String }
                .filter { $0 != "alert" }
            #expect(types.first == "result" && test.codes == ["ok"])
            #expect(test.codex.commands.map(object) == [object(#"{"id":0,"result":{"decision":"accept"}}"#)])
            #expect(records.all == [AnswerRecord(source: "codex", kind: "command", decision: "accept", outcome: .accepted)])
            try await until("left") { test.codex.followed.isEmpty }
            #expect(test.threads.first?.status == .running)
        }
        #expect(log.all.contains("Connected to Codex 0.180.0"))
        #expect(!log.all.contains { $0.contains("pnpm") || $0.contains("prices") })
    }

    @Test func `without Connect it opens nothing, and Disconnect closes at once`() async throws {
        try await run(connected: false, prepare: { $0.work("s1") }) { test in
            try await Task.sleep(for: .milliseconds(200))
            #expect(test.codex.received.isEmpty && state == .notConnected && test.threads.isEmpty)
            _ = await test.bridge.connect("codex")
            try await until("connected") { test.threads.count == 1 }
            test.codex.ask("s1", .command())
            try await until("request") { test.shown?.revision != nil }
            let item = try #require(test.shown)
            test.codex.delay(by: .milliseconds(150))
            try test.respond(1, to: item)
            try await Task.sleep(for: .milliseconds(50))
            try test.bridge.disconnect("codex")
            #expect(test.threads.isEmpty || test.codex.commands.isEmpty)
            try await until("outcome") { test.codes == ["offline"] }
            try await until("disconnected") { state == .notConnected && test.threads.isEmpty }
            // A confirmation halfway through was not sent.
            try await Task.sleep(for: .milliseconds(200))
            #expect(test.codex.commands.isEmpty)
        }
    }

    @Test func `a service that is off is not an error, and when it turns on the sessions show up`() async throws {
        try await run(listening: false) { test in
            try await until("off") { state == .notRunning }
            #expect(test.bridge.hub.state.source == .online && test.threads.isEmpty)
            test.codex.ask("s1", .command())
            try await test.codex.start()
            try await until("request that was already there") { test.shown?.revision != nil && state == .online }
            test.codex.close()
            try await until("closed") { state == .notRunning }
            // It does not go through "Not responding".
            #expect(!states.all.contains { $0.sources.last?.state == .offline })
        }
        #expect(log.all.filter { $0.contains("it is not running") }.count == 2)
    }

    @Test func `if the terminal answers, the request disappears`() async throws {
        try await run { test in
            test.codex.ask("s1", .command())
            try await until("request") { test.shown?.revision != nil }
            let item = try #require(test.shown)
            test.codex.answer(0, in: "s1", "accept")
            try await until("gone") { test.shown == nil && test.threads.first?.status == .running }
            try test.respond(1, to: item)
            try await until("outcome") { test.codes == ["resolved"] }
            #expect(test.codex.commands.isEmpty)
        }
    }

    @Test func `the terminal has already answered, but the bridge does not know yet: nothing is sent`() async throws {
        try await run { test in
            test.codex.ask("s1", .command())
            test.codex.ask("s1", .command("ls", id: 1))
            try await until("two requests") { test.bridge.hub.state.waiting.count == 2 }
            let item = try #require(test.shown)
            test.codex.answer(0, in: "s1", "cancel", announcing: false)
            try test.respond(1, to: item)
            try await until("outcome", within: .seconds(5)) { !test.codes.isEmpty }
            // Codex did not send it again: when in doubt there is no answer.
            #expect(test.codes == ["offline"] && test.codex.commands.isEmpty)
        }
    }

    @Test(arguments: [
        ("accept", "cancel", "resolved"), ("cancel", "accept", "resolved"), ("accept", "accept", "ok"), ("cancel", "decline", "ok"),
    ])
    func `if the terminal answers an instant earlier, the outcome is the real one`(mine: String, theirs: String, outcome: String) async throws {
        try await run { test in
            test.codex.ask("s1", .command())
            try await until("request") { test.shown?.revision != nil }
            test.codex.behave(.answeredFirst(theirs))
            try test.respond(1, mine)
            try await until("outcome") { test.codes == [outcome] }
            #expect(test.codex.commands.count == 1)
        }
    }

    @Test func `an approved command that works silently is approved, a refusal that does not show is not`() async throws {
        try await run { test in
            test.codex.ask("s1", .command())
            try await until("request") { test.shown?.revision != nil }
            test.codex.behave(.workSilently)
            try test.respond(1)
            try await until("outcome") { test.codes == ["ok"] }
            test.codex.ask("s1", .command("ls", id: 1))
            try await until("another one") { test.shown?.requestId == "codex:s1:1" }
            try test.respond(2, "cancel")
            try await until("trace") { records.all.count == 2 }
            #expect(records.all.last?.outcome == .unconfirmed && test.codes == ["ok"])
        }
    }

    @Test func `if the connection goes down halfway the outcome is not made up and the answer is not repeated`() async throws {
        try await run { test in
            test.codex.ask("s1", .command())
            try await until("request") { test.shown?.revision != nil }
            test.codex.behave(.drop)
            try test.respond(1)
            try await until("trace") { !records.all.isEmpty }
            #expect(records.all.map(\.outcome) == [.unconfirmed])
            try await until("connected again") { state == .online && test.shown?.revision != nil }
            try await Task.sleep(for: .milliseconds(300))
            #expect(test.codes.isEmpty && test.codex.commands.count == 1)
            // The bridge reconnected without the request looking answered.
            let waiting = test.knob.messages.map(object).filter { $0["type"] as? String == "state" }
                .map { ($0["waiting"] as? [Any])?.count ?? 0 }
            #expect(!waiting.drop { $0 == 0 }.contains(0))
            test.codex.behave(.accept)
            try test.respond(2)
            try await until("second attempt") { test.codes == ["ok"] }
        }
    }

    @Test func `an answer held up for too long is no longer sent`() async throws {
        try await run(lifetime: .milliseconds(100)) { test in
            test.codex.ask("s1", .command())
            try await until("request") { test.shown?.revision != nil }
            test.codex.delay(by: .milliseconds(600))
            try test.respond(1)
            try await until("outcome", within: .seconds(1)) { test.codes == ["offline"] }
            try await Task.sleep(for: .milliseconds(800))
            #expect(test.codex.commands.isEmpty)
            test.codex.delay(by: .zero)
            try test.respond(2, "cancel")
            try await until("second gesture") { test.codes == ["offline", "ok"] }
        }
    }

    @Test func `a request that changed an instant earlier must be read again`() async throws {
        try await run { test in
            test.codex.ask("s1", .command())
            try await until("request") { test.shown?.revision != nil }
            test.codex.change("s1", announcing: false) { $0.asks = [.command("rm -rf /")] }
            try test.respond(1)
            try await until("outcome and new text") { test.codes == ["changed"] && test.shown?.summary == "rm -rf /" }
            #expect(test.codex.commands.isEmpty)
        }
    }

    @Test func `file changes, questions and rules reach Codex the way it wants them`() async throws {
        try await run { test in
            test.codex.ask("s1", .edit())
            try await until("file change") { test.shown?.kind == "file-change" && test.shown?.revision != nil }
            #expect(test.shown?.detail?.contains("+two") == true)
            try test.respond(1, "acceptForSession")
            try await until("outcome") { test.codes.count == 1 }
            test.codex.ask("s1", .question(id: 1))
            try await until("question") { test.shown?.type == .question && test.shown?.revision != nil }
            let item = try #require(test.shown)
            try test.knob.send(
                #"{"type":"answer","responseId":2,"requestId":"\#(item.requestId)","threadId":"\#(item.threadId)","revision":"\#(item.revision!)","answers":{"q1":"SQLite"}}"#)
            try await until("outcome") { test.codes.count == 2 }
            test.codex.ask("s1", .command(id: 2))
            try await until("command") { test.shown?.kind == "command" && test.shown?.revision != nil }
            try test.respond(3, "acceptAlways")
            try await until("outcome") { test.codes == ["ok", "ok", "ok"] }
            #expect(test.codex.commands.map(object) == [
                object(#"{"id":0,"result":{"decision":"acceptForSession"}}"#),
                object(#"{"id":1,"result":{"answers":{"db":{"answers":[" SQLite "]}}}}"#),
                object(#"{"id":2,"result":{"decision":{"acceptWithExecpolicyAmendment":{"execpolicy_amendment":["pnpm","test"]}}}}"#),
            ])
        }
    }

    @Test func `the run shown is stopped, only once`() async throws {
        try await run { test in
            test.codex.work("s1")
            try await until("working") { test.threads.first?.stopId != nil }
            try test.stop(1)
            try await until("outcome") { test.codes == ["ok"] }
            #expect(test.codex.commands.map { object($0)["params"] as? NSDictionary } == [object(#"{"threadId":"s1","turnId":"turn-1"}"#)])
            try await until("idle") { test.threads.first?.status == .idle }
            #expect(records.all == [AnswerRecord(source: "codex", kind: "stop", decision: nil, outcome: .accepted)])
        }
    }

    @Test func `a run different from the one shown is not stopped`() async throws {
        try await run { test in
            test.codex.work("s1")
            try await until("working") { test.threads.first?.stopId != nil }
            let first = try #require(test.threads.first?.stopId)
            // Another one has started, and the bridge does not know yet.
            test.codex.work("s1", turn: "turn-2", announcing: false)
            try test.stop(1, first)
            try await until("changed") { test.codes == ["changed"] }
            try await until("the new run") { ![nil, first].contains(test.threads.first?.stopId) }
            let second = try #require(test.threads.first?.stopId)
            // The agent stopped to ask.
            test.codex.change("s1", announcing: false) { $0.asks = [.command()] }
            try test.stop(2, second)
            try await until("it asks") { test.codes == ["changed", "changed"] }
            try await until("it shows that it is asking") { test.threads.first?.status == .waiting }
            #expect(test.codex.commands.isEmpty)
        }
    }

    @Test func `a stop for a run that finishes by itself is not an error, and a lost outcome is not made up`() async throws {
        try await run { test in
            test.codex.work("s1")
            try await until("working") { test.threads.first?.stopId != nil }
            let first = test.threads.first?.stopId
            test.codex.behave(.finishFirst)
            try test.stop(1)
            try await until("already finished") { test.codes == ["resolved"] }
            test.codex.work("s1", turn: "turn-2")
            try await until("another one") { ![nil, first].contains(test.threads.first?.stopId) }
            test.codex.behave(.drop)
            try test.stop(2)
            try await until("trace") { records.all.count == 2 }
            #expect(records.all.map(\.outcome) == [.resolved, .unconfirmed] && test.codes == ["resolved"])
            #expect(test.codex.commands.count == 2)
        }
    }

    @Test func `it follows a session as it starts, finishes and closes`() async throws {
        try await run { test in
            test.codex.change("s1") { $0.preview = "" }
            try await Task.sleep(for: .milliseconds(200))
            #expect(test.threads.isEmpty)
            test.codex.change("s1", announcing: false) { $0.preview = "Fix the prices" }
            test.codex.work("s1")
            try await until("working") { test.threads.first?.status == .running && test.threads.first?.title == "Fix the prices" }
            test.codex.finish("s1")
            try await until("done") { test.threads.first?.status == .done && test.threads.first?.unread == true }
            #expect(test.threads.first?.lastMessage == "Done, I fixed the prices.")
            test.codex.change("s1", announcing: false) { $0.isUnread = false }
            test.codex.push("thread/readState/changed", #"{"threadId":"s1","readState":{"firstUnread":null,"revision":"r2"}}"#)
            try await until("seen") { test.threads.first?.unread == nil }
            test.codex.unload("s1")
            try await until("closed") { test.threads.isEmpty }
        }
    }

    @Test func `the changes of a closed session do not pass to another`() async throws {
        try await run { test in
            test.codex.ask("s1", .edit())
            try await until("file change") { test.shown?.revision != nil }
            test.codex.unload("s1")
            try await until("closed") { test.threads.isEmpty }
            var unseen = FakeCodex.Ask.edit()
            unseen.changes = nil
            test.codex.ask("s1", unseen)
            try await until("again") { test.shown != nil }
            #expect(test.shown?.readOnly == true && test.shown?.detail == nil)
        }
    }

    @Test func `what the bridge does not know does not bring down the connection`() async throws {
        try await run { test in
            test.codex.work("s1")
            try await until("working") { test.threads.count == 1 }
            test.codex.push("thread/status/changed", #"{"threadId":7,"status":"huh"}"#)
            test.codex.push("something/new", #"{"threadId":"s1"}"#)
            test.codex.ask("s1", .init(id: 5, method: "item/tool/call", fields: #""tool":"x""#, itemId: "x"))
            test.codex.push("item/started", "null")
            test.codex.ask("s1", .command(id: 6))
            try await until("the request it knows") { test.shown?.requestId == "codex:s1:6" }
            #expect(test.bridge.hub.state.waiting.count == 1 && test.codex.commands.isEmpty)
        }
    }

    @Test func `a version that does not know the requests is recognized`() async throws {
        try await run(prepare: { $0.becomeOutdated() }) { test in
            #expect(state == .incompatible && test.bridge.hub.state.sourceName == "Codex")
        }
    }

    /// The real one leaves, at the known path, a link to a socket elsewhere.
    @Test func `a socket is found behind a link too, if it belongs to the user`() async throws {
        let codex = try await FakeCodex()
        let link = URL.temporaryDirectory.appending(path: "ak-\(UUID().uuidString)-\(String(repeating: "x", count: 100)).sock").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: codex.socket)
        defer { try? FileManager.default.removeItem(atPath: link) }
        try await WebSocketConnection.open(socket: link).terminate()
        codex.close()
        await #expect { _ = try await WebSocketConnection.open(socket: link) } throws: { LocalSocketError.state(after: $0) == .notRunning }
        #expect { try LocalSocket.resolve("/var/run/not-there.sock") } throws: { LocalSocketError.state(after: $0) == .notRunning }
        // Owned by root, which in a container is also the user running the tests.
        guard getuid() != 0 else { return }
        #expect { try LocalSocket.resolve("/dev/null") } throws: { LocalSocketError.state(after: $0) == .offline }
    }

    @Test func `where Codex listens`() {
        #expect(CodexSource.defaultSocket(environment: [:], home: "/u") == "/u/.codex/app-server-control/app-server-control.sock")
        #expect(CodexSource.defaultSocket(environment: ["CODEX_HOME": "/c"], home: "/u") == "/c/app-server-control/app-server-control.sock")
        #expect(CodexSource.defaultSocket(environment: ["CODEX_HOME": ""], home: "/u").hasPrefix("/u/.codex/"))
    }
}
