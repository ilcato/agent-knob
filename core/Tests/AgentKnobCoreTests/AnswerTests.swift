import Foundation
import Testing

@testable import AgentKnobCore

/// The bridge's checks on an answer.
struct AnswerCheckTests {
    static func approval(_ change: (inout WaitingItem) -> Void = { _ in }) -> WaitingItem {
        var item = WaitingItem.approval(
            requestId: "r1", threadId: "t1", createdAt: "2026-12-24T17:42:00Z", kind: "command", summary: "ls",
            detail: "ls", options: [ApprovalOption(decision: "accept"), ApprovalOption(decision: "decline")])
        item.revision = "a"
        change(&item)
        return item
    }

    static let question: WaitingItem = {
        let options = [QuestionOption(label: "A"), QuestionOption(label: "B")]
        var item = WaitingItem.question(
            requestId: "r1", threadId: "t1", createdAt: "2026-12-24T17:42:00Z",
            questions: [
                Question(id: "db", header: "DB", question: "Which one?", options: options),
                Question(id: "ci", header: "CI", question: "Which ones?", options: options, multiSelect: true),
            ])
        item.revision = "a"
        return item
    }()

    static func respond(_ decision: String = "accept", thread: String = "t1") -> KnobAnswer {
        KnobAnswer(requestId: "r1", threadId: thread, revision: "a", choice: .decision(decision))
    }

    static func answer(_ answers: [String: KnobAnswer.Selection]) -> KnobAnswer {
        KnobAnswer(requestId: "r1", threadId: "t1", revision: "a", choice: .answers(answers))
    }

    @Test(arguments: [
        ("valid", approval(), respond(), nil),
        ("changed", approval { $0.revision = "b" }, respond(), .changed),
        ("read-only", approval { $0.readOnly = true }, respond(), .readOnly),
        ("without a revision", approval { $0.revision = nil }, respond(), .readOnly),
        ("another thread", approval(), respond(thread: "t2"), .error),
        ("decision not offered", approval(), respond("acceptAlways"), .error),
        ("truncated command", approval { $0.truncated = true }, respond(), .readOnly),
        ("truncated command, declined", approval { $0.truncated = true }, respond("decline"), nil),
        // Every kind of request can contain commands, not only `command`.
        ("truncated file", approval { ($0.kind, $0.truncated) = ("file-change", true) }, respond(), .readOnly),
        ("truncated file, declined", approval { ($0.kind, $0.truncated) = ("file-change", true) }, respond("decline"), nil),
        ("complete answers", question, answer(["db": .one("A"), "ci": .many(["A", "B"])]), nil),
        ("one question missing", question, answer(["db": .one("A")]), .error),
        ("one question too many", question, answer(["db": .one("A"), "ci": .many(["A"]), "x": .one("A")]), .error),
        ("unknown answer", question, answer(["db": .one("C"), "ci": .many(["A"])]), .error),
        ("no choice", question, answer(["db": .one("A"), "ci": .many([])]), .error),
        ("duplicate choice", question, answer(["db": .one("A"), "ci": .many(["A", "A"])]), .error),
        ("list where one is enough", question, answer(["db": .many(["A"]), "ci": .many(["A"])]), .error),
        ("approving a question", question, respond(), .error),
        ("answering an approval", approval(), answer(["db": .one("A")]), .error),
    ] as [(String, WaitingItem, KnobAnswer, AnswerOutcome?)])
    func `an answer goes through only if the request is still the one shown`(
        name: String, item: WaitingItem, answer: KnobAnswer, expected: AnswerOutcome?
    ) {
        #expect(AnswerDesk.problem(with: answer, to: item) == expected)
    }

    @Test func `what can be read of an incomplete message is kept`() throws {
        func read(_ json: String) throws -> KnobMessage { try JSONDecoder().decode(KnobMessage.self, from: Data(json.utf8)) }
        let broken = try read(#"{"type":"answer","requestId":"r1","threadId":"t1","responseId":7,"answers":null}"#)
        #expect(broken.command == nil && broken.responseId == 7 && broken.requestId == "r1")
        let old = try read(#"{"type":"respond","requestId":"r1","threadId":"t1","decision":"accept"}"#)
        let answer = KnobAnswer(requestId: "r1", threadId: "t1", revision: "", choice: .decision("accept"))
        #expect(old.command == .answer(answer) && old.responseId == nil)
        #expect(
            try read(#"{"type":"stop","threadId":"t1","stopId":"a"}"#).command
                == .stop(KnobStop(threadId: "t1", stopId: "a")))
        #expect(try read(#"{"type":"stop","threadId":"t1"}"#).command == nil)
    }
}

/// Which T3 requests can be answered from the knob.
struct AnswerableTests {
    private func item(_ request: (runtime: String, item: String)) throws -> WaitingItem {
        let json = #"{"runtimeRequests":[\#(request.runtime.replacing("STATUS", with: "pending"))],"turnItems":[\#(request.item)]}"#
        let requests = try JSONDecoder().decode(T3Requests.self, from: Data(json.utf8))
        let first = requests.runtimeRequests[0]
        return Translation.waitingItem(
            for: first, requests.item(for: first), threadId: "t1", home: "")
    }

    private func question(_ options: String, _ fields: String = "") -> String {
        #"[{"id":"q","header":"H","question":"Which one?","options":[\#(options)]\#(fields)}]"#
    }

    @Test func `a complete request can be answered`() throws {
        let answerable = try item(FakeT3.approval())
        #expect(answerable.readOnly == nil)
        #expect(try #require(answerable.revision).count <= KnobProtocol.Limits.revision)
    }

    @Test func `requests that cannot be answered in full or without ambiguity stay read-only`() throws {
        let a = #"{"label":"A"}"#
        let nine = (0..<9).map { #"{"label":"\#($0)"}"# }.joined(separator: ",")
        let long = String(repeating: "x", count: 170)
        let five = "[" + (0..<5).map { #"{"id":"\#($0)","header":"H","question":"Q","options":[\#(a)]}"# }.joined(separator: ",") + "]"
        let cases: [(String, (runtime: String, item: String))] = [
            ("can no longer be answered", FakeT3.approval(capability: "not_resumable")),
            ("the command is missing", FakeT3.approval(prompt: " ")),
            ("only an option for the whole project", FakeT3.approval(options: #"[{"decision":"acceptAlways","label":"P","scope":"project"}]"#)),
            ("free text is needed", FakeT3.question(question("", #","allowCustomAnswer":true"#))),
            ("equal labels", FakeT3.question(question(#"{"label":"A","value":"1"},{"label":"A ","value":"2"}"#))),
            ("equal labels after truncation", FakeT3.question(question(#"{"label":"\#(long)1"},{"label":"\#(long)2"}"#))),
            ("more choices than those shown", FakeT3.question(question(nine, #","multiSelect":true,"minSelections":9"#))),
            ("too many questions", FakeT3.question(five)),
            ("questions with the same id", FakeT3.question(
                #"[{"id":"q","header":"H","question":"1","options":[\#(a)]},{"id":"q","header":"H","question":"2","options":[\#(a)]}]"#)),
            ("question with a cut emoji", FakeT3.question(
                "[{\"id\":\"Which \u{FFFD}\",\"header\":\"H\",\"question\":\"Q\",\"options\":[\(a)]}]")),
            ("value with a cut emoji", FakeT3.question(question("{\"label\":\"A\",\"value\":\"\u{FFFD}\"}"))),
        ]
        for (name, request) in cases {
            let shown = try item(request)
            #expect(shown.readOnly == true && shown.revision == nil, "\(name)")
        }
        #expect(try item(FakeT3.question(question(a))).revision != nil)
        #expect(try item(FakeT3.question(question(a))).questions?.first?.id == "q1")
        #expect(try item(FakeT3.question(question(a), capability: "message")).revision != nil)
    }

    @Test func `an option for the whole project stays on the computer, the others don't`() throws {
        let options = #"[{"decision":"accept","label":"Yes"},{"decision":"acceptAlways","label":"Project","scope":"project"}]"#
        #expect(try item(FakeT3.approval(options: options)).options?.map(\.decision) == ["accept"])
    }

    @Test func `every truncated text is flagged, if it can be answered`() throws {
        let long = String(repeating: "x", count: 170)
        let cut: [(String, (runtime: String, item: String))] = [
            ("label", FakeT3.approval(options: #"[{"decision":"accept","label":"\#(long)"}]"#)),
            ("warning", FakeT3.approval(options: #"[{"decision":"accept","label":"A","warning":"\#(long)"}]"#)),
            ("description", FakeT3.question(question(#"{"label":"A","description":"\#(long)"}"#))),
        ]
        for (name, request) in cut {
            #expect(try item(request).truncated == true, "\(name)")
        }
        #expect(try item(FakeT3.approval()).truncated == nil)
    }

    @Test func `the revision changes with what is approved, even in the truncated part`() throws {
        let long = String(repeating: "x", count: KnobProtocol.Limits.longText + 10)
        let original = try item(FakeT3.approval(prompt: long + "a")).revision
        #expect(try item(FakeT3.approval(prompt: long + "a")).revision == original)
        #expect(try item(FakeT3.approval(prompt: long + "b")).revision != original)
        let options = #"[{"decision":"accept","label":"Yes"}]"#
        #expect(try item(FakeT3.approval(prompt: long + "a", options: options)).revision != original)
    }
}

/// Answers from the gesture on the knob to T3, and back.
@Suite(.timeLimit(.minutes(1)))
@BridgeActor
struct AnswerTests {
    private let states = Collector<BridgeStatus>()
    private let log = Collector<String>()
    private let records = Collector<AnswerRecord>()

    private var state: SourceState? { states.all.last?.sources.first?.state }

    private struct Setup {
        let t3: FakeT3
        let bridge: KnobBridge
        let knob: TestKnob
        let store: FileConfigStore

        /// The request as the knob sees it now.
        @BridgeActor var shown: NSDictionary? {
            let state = knob.messages.map(object).last { $0["type"] as? String == "state" }
            return (state?["waiting"] as? [NSDictionary])?.first
        }

        @BridgeActor var results: [NSDictionary] {
            knob.messages.map(object).filter { $0["type"] as? String == "result" }
        }

        /// What has arrived, alerts excluded: type, outcome and code.
        @BridgeActor func received(after count: Int) -> [String] {
            knob.messages.dropFirst(count).map(object).compactMap { message in
                switch message["type"] as? String {
                case "state": "state:\((message["waiting"] as? [Any])?.count ?? -1)"
                case "result":
                    "\(message["responseId"] ?? "-"):\(message["code"] as? String ?? (message["ok"] as? Bool == true ? "ok" : "?"))"
                default: nil
                }
            }
        }

        @BridgeActor func respond(_ id: Int, _ decision: String = "accept", revision: String? = nil) throws {
            let revision = revision ?? shown?["revision"] as? String ?? ""
            try knob.send(
                #"{"type":"respond","responseId":\#(id),"requestId":"r1","threadId":"t1","revision":"\#(revision)","decision":"\#(decision)"}"#)
        }
    }

    /// A paired bridge, with a connected knob and a request on the screen.
    private func run(
        lifetime: Duration = .seconds(5), asking request: (runtime: String, item: String) = FakeT3.approval(),
        _ body: @BridgeActor (Setup) async throws -> Void
    ) async throws {
        let t3 = try await FakeT3()
        defer { t3.close() }
        let store = FileConfigStore(url: temporaryConfig())
        let source = T3Source(store: store, url: t3.url, answerLifetime: lifetime, log: log.add)
        try await source.connect(with: "CODE")
        // The system chooses the port: it is read from the log.
        let bridge = KnobBridge(
            store: store, port: 0, name: "mac", sources: [source], log: log.add, onAnswer: records.add)
        let running = Task { try await bridge.run(onStatus: states.add) }
        defer { running.cancel() }
        try await until("connected to T3") { bridge.hub.state.source == .online }
        let port = try #require(
            log.all.compactMap { $0.firstMatch(of: #/port (\d+)/#).flatMap { Int($0.1) } }.last)
        let knob = try await TestKnob(port: port, key: store.knobKey())
        let setup = Setup(t3: t3, bridge: bridge, knob: knob, store: store)
        t3.ask(request)
        try await until("request on the knob") { setup.shown != nil }
        try await body(setup)
        running.cancel()
    }

    /// Credentials without the list of permissions, or from which T3 took something away.
    @Test(arguments: [nil, [], ["orchestration:read"], ["orchestration:operate"]] as [[String]?])
    func `with an incomplete connection nothing is shown and nothing is sent`(scopes: [String]?) async throws {
        let t3 = try await FakeT3()
        defer { t3.close() }
        t3.ask(FakeT3.approval(), announcing: false)
        let store = FileConfigStore(url: temporaryConfig())
        let source = T3Source(store: store, url: t3.url, log: log.add)
        try await source.connect(with: "CODE")
        var credentials = try #require(try store.credentials())
        credentials.scopes = scopes
        try store.save(credentials)
        let requests = t3.requests.count
        let bridge = KnobBridge(
            store: store, port: 0, name: "mac", sources: [source], log: log.add, onAnswer: records.add)
        let running = Task { try await bridge.run(onStatus: states.add) }
        defer { running.cancel() }
        try await until("it says so") { state == .incomplete }
        #expect(bridge.hub.state == KnobState(source: .unpaired, sourceName: "T3 Code", threads: [], waiting: []))
        let port = try #require(
            log.all.compactMap { $0.firstMatch(of: #/port (\d+)/#).flatMap { Int($0.1) } }.last)
        let knob = try await TestKnob(port: port, key: store.knobKey())
        try await until("state") { knob.types.contains("state") }
        // A knob that still shows an earlier request.
        try knob.send(#"{"type":"respond","responseId":1,"requestId":"r1","threadId":"t1","revision":"a","decision":"accept"}"#)
        try knob.send(#"{"type":"stop","responseId":2,"threadId":"t1","stopId":"a"}"#)
        try await until("outcomes") { knob.types.filter { $0 == "result" }.count == 2 }
        #expect(records.all.allSatisfy { $0.outcome != .accepted } && t3.commands.isEmpty)
        // It didn't even call it: retrying would change nothing.
        try await Task.sleep(for: .milliseconds(1200))
        #expect(t3.requests.count == requests && state == .incomplete)
        #expect(log.all.filter { $0.contains("It must be connected again") }.count == 1)
    }

    @Test(arguments: [false, true])
    func `the outcome arrives before the state in which the request is gone`(updateFirst: Bool) async throws {
        try await run { test in
            #expect(test.shown?["readOnly"] == nil)
            test.t3.behave(.accept(updateFirst: updateFirst))
            let count = test.knob.messages.count
            try test.respond(1)
            try await until("request gone") { test.shown == nil }
            #expect(test.received(after: count) == ["1:ok", "state:0"])
            #expect(test.results == [object(#"{"type":"result","requestId":"r1","responseId":1,"ok":true}"#)])
            // T3 received a single command, with what is needed and nothing else.
            let command = object(try #require(test.t3.commands.first))
            #expect(test.t3.commands.count == 1)
            #expect(Set(command.allKeys as? [String] ?? []) == ["type", "commandId", "threadId", "requestId", "decision"])
            #expect(command["type"] as? String == "runtime-request.respond" && command["threadId"] as? String == "t1")
            #expect(command["requestId"] as? String == "r1" && command["decision"] as? String == "accept")
            #expect(records.all == [AnswerRecord(source: "t3", kind: "command", decision: "accept", outcome: .accepted)])
        }
    }

    @Test func `the answers to a question map back to T3's ids and values`() async throws {
        // With Claude the id of a question is its text.
        let questions = """
            [{"id":"Which \\"naïve\\" database?","header":"DB","question":"Which one?","options":[{"label":"Post\\u202egres","value":"pg"},{"label":" SQLite "}]},
            {"id":"ci","header":"CI","question":"Which ones?","multiSelect":true,"options":[{"label":"Lint","value":"l"},{"label":"Test"}]}]
            """
        try await run(asking: FakeT3.question(questions)) { test in
            let revision = try #require(test.shown?["revision"] as? String)
            #expect((test.shown?["questions"] as? [NSDictionary])?.map { $0["id"] as? String } == ["q1", "q2"])
            try test.knob.send(
                #"{"type":"answer","responseId":2,"requestId":"r1","threadId":"t1","revision":"\#(revision)","answers":{"q1":"Post<U+202E>gres","q2":["Test","Lint"]}}"#)
            try await until("outcome") { !test.results.isEmpty }
            #expect(test.results.first?["ok"] as? Bool == true)
            let command = object(try #require(test.t3.commands.first))
            #expect(command["answers"] as? NSDictionary == object(#"{"Which \"naïve\" database?":"pg","ci":["Test","l"]}"#))
            #expect(command["decision"] == nil)
            #expect(records.all == [AnswerRecord(source: "t3", kind: "question", decision: nil, outcome: .accepted)])
        }
    }

    @Test func `if T3 refuses, the request stays and can be retried`() async throws {
        try await run { test in
            test.t3.behave(.refuse)
            try test.respond(1)
            try await until("refusal") { test.results.count == 1 }
            #expect(test.results[0]["code"] as? String == "error" && test.shown != nil)
            test.t3.behave(.accept(updateFirst: false))
            try test.respond(2)
            try await until("second attempt") { test.results.count == 2 }
            #expect(test.results[1]["ok"] as? Bool == true)
            // A new gesture is a new command.
            let ids = test.t3.commands.map { object($0)["commandId"] as? String }
            #expect(ids.count == 2 && ids[0] != ids[1])
        }
    }

    @Test func `a request resolved in the meantime does not get the answer`() async throws {
        try await run { test in
            // T3 already knows, but hasn't yet told whoever follows the list.
            test.t3.resolve(announcing: false)
            let count = test.knob.messages.count
            try test.respond(1)
            try await until("outcome and state") { test.received(after: count).count >= 2 }
            #expect(test.received(after: count).first == "1:resolved")
            #expect(test.t3.commands.isEmpty)
        }
        // Resolved just while the answer is on its way: T3 refuses it.
        try await run { test in
            test.t3.behave(.resolvedElsewhere)
            try test.respond(1)
            try await until("outcome") { !test.results.isEmpty }
            #expect(test.results[0]["code"] as? String == "resolved" && test.t3.commands.count == 1)
        }
    }

    @Test func `a changed request must be read again`() async throws {
        try await run { test in
            let before = try #require(test.shown?["revision"] as? String)
            test.t3.ask(FakeT3.approval(prompt: "rm -rf /"), announcing: false)
            let count = test.knob.messages.count
            try test.respond(1)
            try await until("outcome and state") { test.received(after: count).count >= 2 }
            #expect(test.received(after: count).prefix(2) == ["1:changed", "state:1"])
            #expect(test.t3.commands.isEmpty)
            #expect(test.shown?["summary"] as? String == "rm -rf /" && test.shown?["revision"] as? String != before)
            // With the new revision it can be answered.
            try test.respond(2, "decline")
            try await until("declined") { test.results.count == 2 }
            #expect(test.results[1]["ok"] as? Bool == true)
        }
    }

    @Test func `if the connection drops halfway the outcome is not made up and the answer is not repeated`() async throws {
        try await run { test in
            test.t3.behave(.drop)
            try test.respond(1)
            try await until("command reached T3") { test.t3.commands.count == 1 }
            try await until("trace in the log") { !records.all.isEmpty }
            #expect(records.all.map(\.outcome) == [.unconfirmed])
            // The bridge reconnects by itself: it must not send anything again.
            try await Task.sleep(for: .milliseconds(1500))
            #expect(test.results.isEmpty && test.t3.commands.count == 1)
            #expect(test.bridge.hub.state.source == .online && test.shown?["revision"] != nil)
            // The second attempt is the user's.
            test.t3.behave(.accept(updateFirst: false))
            try test.respond(2)
            try await until("second attempt") { !test.results.isEmpty }
            #expect(test.received(after: 0).contains("2:ok") && test.t3.commands.count == 2)
        }
    }

    @Test func `two equal answers have a single outcome, a different one is refused`() async throws {
        try await run { test in
            test.t3.behave(.ignore)
            try test.respond(1)
            try await until("command reached T3") { test.t3.commands.count == 1 }
            try test.respond(2)
            try test.respond(3, "decline")
            try await until("the different one") { test.results.count == 1 }
            #expect(test.received(after: 0).last == "3:error")
            test.t3.resolve(announcing: false)
            test.t3.acceptLate()
            try await until("the equal ones") { test.results.count == 3 }
            #expect(test.received(after: 0).suffix(2) == ["1:ok", "2:ok"])
            #expect(test.t3.commands.count == 1)
            // Accepted, but still on the screen: no other command is sent.
            try test.respond(4)
            try await until("the late one") { test.results.count == 4 }
            #expect(test.results[3]["code"] as? String == "resolved" && test.t3.commands.count == 1)
        }
    }

    @Test func `with T3 disconnected the answer is discarded, not queued`() async throws {
        try await run { test in
            test.t3.drop()
            try await until("disconnected") { test.bridge.hub.state.source == .offline }
            try test.respond(1)
            try await until("outcome") { !test.results.isEmpty }
            #expect(test.results[0]["code"] as? String == "offline" && test.shown?["revision"] != nil)
            #expect(test.results[0]["origin"] as? String == "T3")
            try await until("connected again") { test.bridge.hub.state.source == .online }
            try await Task.sleep(for: .milliseconds(300))
            #expect(test.t3.commands.isEmpty)
        }
    }

    @Test func `an answer held up for too long is no longer sent`() async throws {
        try await run(lifetime: .milliseconds(100)) { test in
            test.t3.delayDetails(by: .milliseconds(1500))
            try test.respond(1)
            // It is known that it wasn't sent: the knob must not wait for T3 to find out.
            try await until("outcome", within: .seconds(1)) { !test.results.isEmpty }
            #expect(test.results[0]["code"] as? String == "offline")
            // Not even when T3 finally responds.
            try await Task.sleep(for: .milliseconds(1700))
            #expect(test.t3.commands.isEmpty && test.results.count == 1)
            // The user changed their mind: the second gesture is free.
            test.t3.delayDetails(by: .zero)
            try test.respond(2, "decline")
            try await until("second gesture") { test.results.count == 2 }
            #expect(test.t3.commands.map { object($0)["decision"] as? String } == ["decline"])
        }
    }

    @Test func `a subagent's request goes to its own thread, not to the one shown`() async throws {
        try await run { test in
            test.t3.resolve()
            try await until("gone") { test.shown == nil }
            test.t3.ask(FakeT3.approval(), announcing: false)
            let child = FakeT3.thread(isPending: true).replacing(#""id":"t1""#, with: #""id":"t2""#)
                .replacing(#""parentThreadId":null,"relationshipToParent":null"#, with: #""parentThreadId":"t1","relationshipToParent":"subagent""#)
            let parent = FakeT3.thread(isPending: false)
            for thread in [parent, child] {
                test.t3.push(#"{"kind":"thread.updated","location":"active","thread":\#(thread)}"#)
            }
            try await until("on the parent") { test.shown?["threadId"] as? String == "t1" }
            try test.respond(1)
            try await until("outcome") { !test.results.isEmpty }
            #expect(test.results[0]["ok"] as? Bool == true)
            #expect(test.t3.commands.map { object($0)["threadId"] as? String } == ["t2"])
        }
    }

    @Test func `disconnected during a token renewal, it stays disconnected`() async throws {
        try await run { test in
            var expiring = try #require(try test.store.credentials())
            expiring.expiresAt = Date().timeIntervalSince1970 * 1000
            try test.store.save(expiring)
            test.t3.delayTokens(by: .milliseconds(500))
            func renewals() -> Int { test.t3.requests.filter { $0.contains("subject_token=token-") }.count }
            let count = renewals()
            test.t3.drop()
            try await until("renewal started") { renewals() > count }
            try test.bridge.disconnect("t3")
            try await Task.sleep(for: .milliseconds(1200))
            #expect(try test.store.credentials() == nil)
            #expect(state == .notConnected && !test.t3.isOpen && test.shown == nil)
        }
    }

    @Test func `if the user cancels while T3 is responding, the earlier connection stays as it was`() async throws {
        try await run { test in
            let before = try test.store.credentials()
            test.t3.delayTokens(by: .milliseconds(300))
            let connecting = Task { await test.bridge.connect("t3", with: "CODE") }
            try await Task.sleep(for: .milliseconds(100))
            connecting.cancel()
            #expect(await connecting.value != nil)
            try await Task.sleep(for: .milliseconds(400))
            #expect(try test.store.credentials() == before && state == .online)
        }
    }

    private func occupyBridge(for seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

    @Test func `an answer halfway through when the user disconnects T3 is not sent`() async throws {
        try await run { test in
            test.t3.delayDetails(by: .milliseconds(150))
            try test.respond(1)
            try await Task.sleep(for: .milliseconds(80))
            // The bridge is busy while T3 sends the details: it reads them only after the user has disconnected.
            occupyBridge(for: 0.3)
            try test.bridge.disconnect("t3")
            try await until("outcome") { !test.results.isEmpty }
            #expect(test.results[0]["code"] as? String == "offline")
            try await Task.sleep(for: .milliseconds(400))
            #expect(test.t3.commands.isEmpty)
        }
    }

    @Test func `an answer that was on its way while the Mac slept is no longer valid`() async throws {
        let slept = Collector<Duration>()
        var timing = KnobServer.Timing()
        timing.sleptTime = { slept.all.last ?? .zero }
        let received = Collector<Int>()
        try await withServer(Hub(), timing: timing, onCommand: { _, _ in received.add(1) }) { server in
            let knob = try await TestKnob(port: server.port)
            try await until("connected") { knob.messages.count == 2 }
            let respond = #"{"type":"respond","responseId":1,"requestId":"r1","threadId":"t1","revision":"a","decision":"accept"}"#
            slept.add(.seconds(3600))
            try knob.send(respond)
            try await until("refused") { knob.messages.count == 3 }
            #expect(knob.messages[2].contains("offline") && received.all.isEmpty)
            // The next gesture is from now.
            try knob.send(respond)
            try await until("forwarded") { received.all.count == 1 }
        }
    }

    @Test func `every request with an answer in progress waits for its own outcome`() {
        let hub = Hub()
        var second = AnswerCheckTests.approval()
        second.requestId = "r2"
        hub.update(
            "t3", state: .online, threads: [thread(.waiting)], waiting: [AnswerCheckTests.approval(), second])
        hub.answerStarted(.request("r1"))
        hub.answerStarted(.request("r2"))
        hub.update("t3", state: .online, threads: [thread(.running)], waiting: [])
        hub.answerEnded(.request("r1"))
        #expect(hub.state.waiting.count == 2)
        hub.answerEnded(.request("r2"))
        #expect(hub.state.waiting.isEmpty)
    }

    @Test func `a dropped connection does not make the request disappear before the outcome`() {
        let hub = Hub()
        hub.update("t3", state: .online, threads: [thread(.waiting)], waiting: [AnswerCheckTests.approval()])
        hub.answerStarted(.request("r1"))
        hub.update("t3", state: .online, threads: [thread(.running)], waiting: [])
        hub.setState(.offline, of: "t3")
        #expect(hub.state.waiting.count == 1 && hub.state.source == .online)
        hub.answerEnded(.request("r1"))
        #expect(hub.state.waiting.isEmpty && hub.state.source == .offline)
    }

    @Test func `a truncated command can only be declined`() async throws {
        let long = String(repeating: "x", count: KnobProtocol.Limits.longText + 1)
        try await run(asking: FakeT3.approval(prompt: long)) { test in
            #expect(test.shown?["truncated"] as? Bool == true)
            try test.respond(1)
            try await until("outcome") { test.results.count == 1 }
            #expect(test.results[0]["code"] as? String == "read_only" && test.t3.commands.isEmpty)
            try test.respond(2, "decline")
            try await until("declined") { test.results.count == 2 }
            #expect(test.results[1]["ok"] as? Bool == true)
        }
    }

    @Test func `if T3 revokes the access it must be connected again, and it does not look closed`() async throws {
        try await run { test in
            test.t3.revoke()
            try await until("revoked") { state == .revoked }
            #expect(test.bridge.hub.state.source == .unpaired && test.bridge.hub.state.sourceName == "T3 Code")
            try test.respond(1, revision: "old")
            try await until("outcome") { !test.results.isEmpty }
            #expect(test.results[0]["ok"] as? Bool == false && test.t3.commands.isEmpty)
        }
    }

    /// It can deny executing, or reading.
    @Test(arguments: [true, false])
    func `if T3 denies a permission once connected it is as if it had been missing from the start`(whenAnswering: Bool) async throws {
        try await run { test in
            if whenAnswering {
                test.t3.behave(.unauthorized)
                try test.respond(1)
                try await until("outcome") { !test.results.isEmpty }
                #expect(test.results[0]["code"] as? String == "read_only")
            } else {
                test.t3.denyReading()
                test.t3.announce()
            }
            try await until("incomplete permissions") { state == .incomplete }
            // No read-only agents.
            try await until("on the knob") { test.shown == nil }
            #expect(test.bridge.hub.state == KnobState(source: .unpaired, sourceName: "T3 Code", threads: [], waiting: []))
            try await until("connection closed") { !test.t3.isOpen }
            #expect(!states.all.contains { $0.sources.first?.state == .offline })
            // The bridge remembers it: at the next start things don't look all fine.
            let missing = try #require(try test.store.credentials()).missingPermissions
            #expect(missing == [whenAnswering ? .operate : .read])
            let commands = test.t3.commands.count
            try test.respond(2, revision: "old")
            try await until("another attempt") { test.results.count == (whenAnswering ? 2 : 1) }
            #expect(test.t3.commands.count == commands)
        }
    }

    @Test func `after a denied permission a new code puts everything right`() async throws {
        try await run { test in
            test.t3.behave(.unauthorized)
            try test.respond(1)
            try await until("incomplete permissions") { state == .incomplete }
            test.t3.behave(.accept(updateFirst: false))
            #expect(await test.bridge.connect("t3", with: "CODE") == nil)
            try await until("the request is there again") { test.shown?["revision"] != nil }
            try test.respond(2)
            try await until("outcome") { test.results.count == 2 }
            #expect(test.results[1]["ok"] as? Bool == true && !log.all.contains { $0.contains("CODE") })
        }
    }

    @Test func `if it denies it when the bridge reconnects it does not look closed`() async throws {
        try await run { test in
            test.t3.denyTicket()
            try await until("incomplete permissions") { state == .incomplete }
            try await until("on the knob") { test.bridge.hub.state.source == .unpaired && test.shown == nil }
        }
    }

    @Test func `a renewal with fewer permissions is not enough`() async throws {
        try await run { test in
            var expiring = try #require(try test.store.credentials())
            expiring.expiresAt = Date().timeIntervalSince1970 * 1000
            try test.store.save(expiring)
            test.t3.renew(with: "orchestration:read")
            test.t3.drop()
            try await until("incomplete permissions") { state == .incomplete }
            #expect(test.bridge.hub.state.threads.isEmpty)
        }
    }

    @Test func `the text of the requests does not end up in the log`() async throws {
        try await run(asking: FakeT3.approval(prompt: "secret-command")) { test in
            try test.respond(1, "made-up-decision")
            try test.respond(2, "decline")
            try await until("outcomes") { records.all.count == 2 }
            #expect(records.all.map(\.outcome) == [.error, .accepted])
            #expect(records.all.map(\.decision) == ["?", "decline"])
            // Nor does the text of a T3 error, which can contain that of the question.
            try await until("the first one is gone") { test.shown == nil }
            test.t3.ask(FakeT3.approval(prompt: "secret-command-2"))
            try await until("another request") { test.shown?["summary"] as? String == "secret-command-2" }
            test.t3.behave(.refuse)
            try test.respond(3)
            try await until("refusal") { records.all.count == 3 }
            #expect(log.all.contains { $0.contains("OrchestrationV2DispatchCommandError") })
            #expect(!log.all.contains { $0.contains("secret") || $0.contains("made-up") })
        }
    }

    @Test func `an answer with every limit at its maximum arrives whole, one that is too big does not`() async throws {
        let labels = (0..<8).map { "\($0)" + String(repeating: "€", count: 159) }
        let options = labels.map { #"{"label":"\#($0)"}"# }.joined(separator: ",")
        // T3's ids can be very long too: they don't reach the knob.
        let long = String(repeating: "€", count: 4000)
        let questions = ["a", "b", "c", "d"].map {
            #"{"id":"\#($0)\#(long)","header":"H","question":"Q","multiSelect":true,"options":[\#(options)]}"#
        }
        try await run(asking: FakeT3.question("[\(questions.joined(separator: ","))]")) { test in
            let revision = try #require(test.shown?["revision"] as? String)
            let list = "[" + labels.map { "\"\($0)\"" }.joined(separator: ",") + "]"
            let answers = (1...4).map { "\"q\($0)\":\(list)" }.joined(separator: ",")
            try test.knob.send(
                #"{"type":"answer","responseId":1,"requestId":"r1","threadId":"t1","revision":"\#(revision)","answers":{\#(answers)}}"#)
            try await until("outcome") { !test.results.isEmpty }
            #expect(test.results[0]["ok"] as? Bool == true)
            try test.knob.send(#"{"type":"respond","decision":"\#(String(repeating: "x", count: 33_000))"}"#)
            try await until("close") { test.knob.closeCode != nil }
            #expect(test.knob.closeCode == 1009)
        }
    }

    @Test func `if the outcome is late the state does not stay stuck`() async throws {
        let hub = Hub(holdLimit: .milliseconds(80))
        let item = AnswerCheckTests.approval()
        hub.update("t3", state: .online, threads: [thread(.waiting)], waiting: [item])
        hub.answerStarted(.request("r1"))
        // The other changes go through, the one in which the request disappears waits.
        hub.update("t3", state: .online, threads: [thread(.waiting, title: "new")], waiting: [item])
        #expect(hub.state.threads[0].title == "new")
        hub.update("t3", state: .online, threads: [thread(.running)], waiting: [])
        #expect(hub.state.waiting.count == 1)
        try await until("published anyway", within: .seconds(2)) { hub.state.waiting.isEmpty }
        // With a known outcome there is no wait at all.
        hub.update("t3", state: .online, threads: [thread(.waiting)], waiting: [item])
        hub.update("t3", state: .online, threads: [thread(.running)], waiting: [])
        hub.answerEnded(.request("r1"))
        #expect(hub.state.waiting.isEmpty)
    }
}

/// Stopping an agent, from the gesture on the knob to T3, and back. What also holds for answers
/// is already tested there.
@Suite(.timeLimit(.minutes(1)))
@BridgeActor
struct StopTests {
    private let states = Collector<BridgeStatus>()
    private let log = Collector<String>()
    private let records = Collector<AnswerRecord>()

    private struct Setup {
        let t3: FakeT3
        let bridge: KnobBridge
        let knob: TestKnob

        /// The thread as the knob sees it now.
        @BridgeActor var shown: NSDictionary? {
            let state = knob.messages.map(object).last { $0["type"] as? String == "state" }
            return (state?["threads"] as? [NSDictionary])?.first
        }
        @BridgeActor var stopId: String? { shown?["stopId"] as? String }

        /// What has arrived: the outcomes, and the states with the run that can be stopped.
        @BridgeActor func received(after count: Int = 0) -> [String] {
            knob.messages.dropFirst(count).map(object).compactMap { message in
                switch message["type"] as? String {
                case "state":
                    (message["threads"] as? [NSDictionary])?.first.map {
                        "\($0["status"] ?? "?")\($0["stopId"] == nil ? "" : "+stop")"
                    }
                case "result":
                    "\(message["responseId"] ?? "-"):\(message["code"] as? String ?? (message["ok"] as? Bool == true ? "ok" : "?"))"
                default: nil
                }
            }
        }
        @BridgeActor var results: [String] { received().filter { $0.contains(":") } }

        @BridgeActor func stop(_ id: Int, _ stopId: String? = nil) throws {
            let stopId = stopId ?? self.stopId ?? ""
            try knob.send(#"{"type":"stop","responseId":\#(id),"threadId":"t1","stopId":"\#(stopId)"}"#)
        }
    }

    /// A paired bridge, with a connected knob and a working agent.
    private func run(
        lifetime: Duration = .seconds(5), _ body: @BridgeActor (Setup) async throws -> Void
    ) async throws {
        let t3 = try await FakeT3()
        defer { t3.close() }
        t3.work(on: "run-1", announcing: false)
        let store = FileConfigStore(url: temporaryConfig())
        let source = T3Source(store: store, url: t3.url, answerLifetime: lifetime, log: log.add)
        try await source.connect(with: "CODE")
        let bridge = KnobBridge(
            store: store, port: 0, name: "mac", sources: [source], log: log.add, onAnswer: records.add)
        let running = Task { try await bridge.run(onStatus: states.add) }
        defer { running.cancel() }
        try await until("working") {
            bridge.hub.state.threads.first.map { $0.status == .running && $0.stopId != nil } == true
        }
        let port = try #require(
            log.all.compactMap { $0.firstMatch(of: #/port (\d+)/#).flatMap { Int($0.1) } }.last)
        let knob = try await TestKnob(port: port, key: store.knobKey())
        let setup = Setup(t3: t3, bridge: bridge, knob: knob)
        try await until("on the knob") { setup.shown != nil }
        try await body(setup)
    }

    @Test(arguments: [false, true])
    func `T3 receives the exact run, and the outcome arrives before the state`(updateFirst: Bool) async throws {
        try await run { test in
            let stopId = try #require(test.stopId)
            #expect(stopId.count == 32 && !stopId.contains("run"))
            test.t3.behave(.accept(updateFirst: updateFirst))
            let count = test.knob.messages.count
            try test.stop(1)
            try await until("it can no longer be stopped") { test.stopId == nil }
            // Working until the agent really stops.
            #expect(test.received(after: count) == ["1:ok", "running"])
            let command = object(try #require(test.t3.commands.first))
            #expect(test.t3.commands.count == 1 && (command["commandId"] as? String)?.isEmpty == false)
            #expect(Set(command.allKeys as? [String] ?? []) == ["type", "commandId", "threadId", "runId", "holdQueue"])
            #expect(command["type"] as? String == "run.interrupt" && command["threadId"] as? String == "t1")
            #expect(command["runId"] as? String == "run-1" && command["holdQueue"] as? Bool == true)
            #expect(records.all == [AnswerRecord(source: "t3", kind: "stop", decision: nil, outcome: .accepted)])
            test.t3.work(on: "")
            try await until("idle") { test.shown?["status"] as? String == "idle" }
            // The next run is a different one.
            test.t3.work(on: "run-2")
            try await until("working again") { test.stopId != nil }
            #expect(test.stopId != stopId)
        }
    }

    @Test func `a run that has already finished is not stopped`() async throws {
        // T3 already knows, but hasn't yet told whoever follows the list.
        try await run { test in
            test.t3.work(on: "", announcing: false)
            let count = test.knob.messages.count
            try test.stop(1)
            try await until("outcome and state") { test.received(after: count).count >= 2 }
            #expect(test.received(after: count).prefix(2) == ["1:resolved", "running"])
            #expect(test.t3.commands.isEmpty)
        }
        // The knob knows too, but the gesture had already been made.
        try await run { test in
            let stopId = test.stopId
            test.t3.work(on: "")
            try await until("idle") { test.shown?["status"] as? String == "idle" }
            try test.stop(1, stopId)
            try await until("outcome") { !test.results.isEmpty }
            #expect(test.results == ["1:resolved"] && test.t3.commands.isEmpty)
        }
        // It finishes just while the command is on its way: T3 refuses it.
        try await run { test in
            test.t3.behave(.resolvedElsewhere)
            try test.stop(1)
            try await until("outcome") { !test.results.isEmpty }
            #expect(test.results == ["1:resolved"] && test.t3.commands.count == 1)
        }
    }

    @Test func `a run started later is not stopped`() async throws {
        try await run { test in
            test.t3.work(on: "run-2", announcing: false)
            let count = test.knob.messages.count
            try test.stop(1)
            try await until("outcome and state") { test.received(after: count).count >= 2 }
            #expect(test.received(after: count).prefix(2) == ["1:changed", "running"])
            #expect(test.t3.commands.isEmpty)
            // When T3 says so, the new one can be stopped.
            test.t3.announce()
            try await until("the new one") { test.stopId != nil }
            try test.stop(2, "old")
            try test.stop(3)
            try await until("outcomes") { test.results.count == 3 }
            #expect(test.results == ["1:changed", "2:changed", "3:ok"])
            #expect(test.t3.commands.map { object($0)["runId"] as? String } == ["run-2"])
        }
        // The bridge already knows, but hasn't updated the knob yet.
        try await run { test in
            let stopId = test.stopId
            test.t3.work(on: "run-2")
            try await Task.sleep(for: .milliseconds(40))
            try test.stop(1, stopId)
            try await until("outcome") { !test.results.isEmpty }
            #expect(test.results == ["1:changed"] && test.t3.commands.isEmpty)
            try await until("the new one") { test.stopId != nil && test.stopId != stopId }
        }
    }

    @Test func `if someone is already stopping it, it is not asked again`() async throws {
        try await run { test in
            let stopId = test.stopId
            test.t3.work(on: "run-1", isStopping: true)
            try await until("button gone") { test.stopId == nil }
            #expect(test.shown?["status"] as? String == "running")
            try test.stop(1, stopId)
            try await until("outcome") { !test.results.isEmpty }
            #expect(test.results == ["1:read_only"] && test.t3.commands.isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func `while it is stopping it cannot be stopped again, not even if another message arrives`(
        fromComputer: Bool
    ) async throws {
        try await run { test in
            if fromComputer { test.t3.work(on: "run-1", isStopping: true) } else { try test.stop(1) }
            try await until("button gone") { test.stopId == nil }
            // The user writes again: for T3 the latest run is the new one, and nobody has stopped it.
            test.t3.work(on: "run-1", isStopping: true, queued: "run-2")
            try await Task.sleep(for: .milliseconds(400))
            #expect(test.stopId == nil && test.shown?["status"] as? String == "running")
            // When it really starts, it can be stopped.
            test.t3.work(on: "run-2")
            try await until("the new one") { test.stopId != nil }
        }
    }

    @Test func `if the bridge does not know it is already stopping, it asks T3`() async throws {
        try await run { test in
            let stopId = test.stopId
            // As after a bridge restart: the list only mentions the queued message.
            test.t3.work(on: "run-1", isStopping: false, queued: "run-2")
            try await Task.sleep(for: .milliseconds(300))
            test.t3.work(on: "run-1", isStopping: true, queued: "run-2", announcing: false)
            #expect(test.stopId == stopId)
            try test.stop(1)
            try await until("outcome") { !test.results.isEmpty }
            #expect(test.results == ["1:resolved"] && test.t3.commands.isEmpty)
            try await until("button gone") { test.stopId == nil }
        }
    }

    @Test func `if T3 records the stop but responds with an error, the outcome is the real one`() async throws {
        try await run { test in
            test.t3.behave(.acceptButFail)
            try test.stop(1)
            try await until("outcome") { !test.results.isEmpty }
            #expect(test.results == ["1:ok"])
            try await until("button gone") { test.stopId == nil }
        }
    }

    @Test func `if T3 never responds, the next run can be stopped`() async throws {
        try await run { test in
            test.t3.behave(.ignore)
            try test.stop(1)
            try await until("command reached T3") { test.t3.commands.count == 1 }
            let old = test.stopId
            test.t3.work(on: "run-2")
            try await until("the new one") { test.stopId != nil && test.stopId != old }
            test.t3.behave(.accept(updateFirst: false))
            try test.stop(2)
            try await until("stopped") { test.results == ["2:ok"] }
            #expect(test.t3.commands.map { object($0)["runId"] as? String } == ["run-1", "run-2"])
        }
    }

    @Test func `a run that was stopped and then retried can be stopped again`() async throws {
        // To retry it T3 reuses the same id.
        try await run { test in
            let stopId = test.stopId
            try test.stop(1)
            try await until("accepted") { test.results == ["1:ok"] && test.stopId == nil }
            test.t3.work(on: "")
            try await until("idle") { test.shown?["status"] as? String == "idle" }
            test.t3.work(on: "run-1")
            try await until("retried") { test.stopId == stopId }
        }
        // Even if T3 accepted when the knob already saw it as idle.
        try await run { test in
            test.t3.behave(.ignore)
            try test.stop(1)
            try await until("command reached T3") { test.t3.commands.count == 1 }
            test.t3.work(on: "")
            try await until("idle") { test.shown?["status"] as? String == "idle" }
            test.t3.acceptLate()
            try await until("outcome") { test.results == ["1:ok"] }
            test.t3.work(on: "run-1")
            try await until("retried") { test.stopId != nil }
            test.t3.behave(.accept(updateFirst: false))
            try test.stop(2)
            try await until("stopped again") { test.results == ["1:ok", "2:ok"] }
        }
    }

    @Test func `a run finished while the state waits for another outcome is not read-only`() {
        let hub = Hub()
        let desk = AnswerDesk(hub: hub, source: { _ in nil })
        var working = thread(.running, id: "t2")
        working.stopId = "a"
        hub.update(
            "t3", state: .online, threads: [thread(.waiting), working], waiting: [AnswerCheckTests.approval()])
        hub.answerStarted(.request("r1"))
        hub.update("t3", state: .online, threads: [thread(.running), thread(.done, id: "t2")], waiting: [])
        #expect(hub.state.threads.contains { $0.stopId == "a" })
        let codes = Collector<String>()
        desk.receive(
            .stop(KnobStop(threadId: "t2", stopId: "a")),
            from: .init(send: { _, code, _ in codes.add(code?.rawValue ?? "ok") }, sendState: {}))
        #expect(codes.all == ["resolved"])
    }

    @Test func `two equal stops have a single outcome, one for another run is refused`() async throws {
        try await run { test in
            test.t3.behave(.ignore)
            try test.stop(1)
            try await until("command reached T3") { test.t3.commands.count == 1 }
            try test.stop(2)
            try test.stop(3, "other")
            try await until("the different one") { test.results == ["3:changed"] }
            test.t3.acceptLate()
            try await until("the equal ones") { test.results.count == 3 }
            #expect(test.results == ["3:changed", "1:ok", "2:ok"] && test.t3.commands.count == 1)
        }
    }

    @Test func `if T3 drops halfway the outcome is not made up and the stop is not repeated`() async throws {
        try await run { test in
            test.t3.behave(.drop)
            try test.stop(1)
            try await until("trace in the log") { !records.all.isEmpty }
            #expect(records.all == [AnswerRecord(source: "t3", kind: "stop", decision: nil, outcome: .unconfirmed)])
            try await Task.sleep(for: .milliseconds(1500))
            #expect(test.results.isEmpty && test.t3.commands.count == 1 && test.stopId != nil)
        }
        // With T3 already disconnected it is known at once that it wasn't sent, and it isn't sent later.
        try await run { test in
            let stopId = test.stopId
            test.t3.drop()
            try await until("disconnected") { test.bridge.hub.state.source == .offline }
            try test.stop(1, stopId)
            try await until("outcome") { !test.results.isEmpty }
            #expect(test.results == ["1:offline"])
            try await until("connected again") { test.bridge.hub.state.source == .online }
            try await Task.sleep(for: .milliseconds(300))
            #expect(test.t3.commands.isEmpty)
        }
    }

    @Test func `a stop held up for too long is no longer sent`() async throws {
        try await run(lifetime: .milliseconds(100)) { test in
            test.t3.delayDetails(by: .milliseconds(1000))
            try test.stop(1)
            try await until("outcome", within: .milliseconds(800)) { !test.results.isEmpty }
            #expect(test.results == ["1:offline"])
            try await Task.sleep(for: .milliseconds(1200))
            #expect(test.t3.commands.isEmpty && test.stopId != nil)
        }
    }

    @Test func `if T3 refuses, the run stays and can be retried`() async throws {
        try await run { test in
            test.t3.behave(.refuse)
            try test.stop(1)
            try await until("refusal") { test.results == ["1:error"] }
            #expect(test.stopId != nil)
            test.t3.behave(.accept(updateFirst: false))
            try test.stop(2)
            try await until("second attempt") { test.results == ["1:error", "2:ok"] }
            let ids = test.t3.commands.map { object($0)["commandId"] as? String }
            #expect(ids.count == 2 && ids[0] != ids[1])
        }
    }

    @Test func `if T3 denies stopping an agent, the connection is incomplete`() async throws {
        try await run { test in
            test.t3.behave(.unauthorized)
            try test.stop(1)
            try await until("outcome") { !test.results.isEmpty }
            #expect(test.results == ["1:read_only"])
            try await until("no agents") { test.shown == nil }
            #expect(states.all.last?.sources.first?.state == .incomplete && test.bridge.hub.state.source == .unpaired)
        }
    }

    @Test func `only a working agent is stopped`() {
        let stop = KnobStop(threadId: "t1", stopId: "a")
        func problem(_ status: ThreadStatus, _ stopId: String? = "a") -> AnswerOutcome? {
            var shown = thread(status)
            shown.stopId = stopId
            return AnswerDesk.problem(with: stop, in: [shown])
        }
        #expect(problem(.running) == nil)
        #expect(problem(.running, "b") == .changed)
        #expect(problem(.running, nil) == .readOnly)
        #expect(problem(.done) == .resolved && problem(.idle) == .resolved && problem(.error) == .resolved)
        // It hasn't finished: it is waiting for an answer.
        #expect(problem(.waiting, nil) == .changed)
        #expect(AnswerDesk.problem(with: stop, in: []) == .resolved)
    }
}
