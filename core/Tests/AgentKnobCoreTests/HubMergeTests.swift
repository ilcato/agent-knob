import Foundation
import Testing

@testable import AgentKnobCore

/// The merge of the connected programs. None counts more than the others because of its position: what
/// counts is what they declare and whether they respond.
@BridgeActor
struct HubMergeTests {
    private func hub(dropGrace: Duration = .seconds(10)) -> Hub { Hub(sources: [.t3, .other], dropGrace: dropGrace) }

    private func agent(_ status: ThreadStatus, _ id: String, since: String? = nil) -> ThreadSummary {
        var agent = thread(status, id: id)
        agent.since = since
        return agent
    }

    @Test func `with equal importance the most recently changed comes first, and every source keeps its own order`() {
        let hub = hub()
        hub.update(
            "t3", state: .online,
            threads: [
                agent(.waiting, "a", since: "2026-12-25T10:00:00.000Z"), agent(.running, "b", since: "2026-12-25T08:00:00.000Z"),
                agent(.running, "c", since: "2026-12-25T11:00:00.000Z"), agent(.idle, "d"),
            ], waiting: [])
        hub.update(
            "other", state: .online,
            threads: [
                agent(.waiting, "w", since: "2026-12-25T10:30:00.000Z"), agent(.error, "x"),
                agent(.running, "y", since: "2026-12-25T09:00:00.000Z"),
            ], waiting: [])
        #expect(hub.state.threads.map(\.id) == ["w", "a", "x", "y", "b", "c", "d"])
    }

    @Test func `the limits apply to the total`() {
        let hub = hub()
        func item(_ id: String, _ thread: String, _ minute: Int) -> WaitingItem {
            .approval(
                requestId: id, threadId: thread, createdAt: "2026-12-25T10:\(minute + 10):00.000Z", kind: "permission",
                summary: "", options: [], readOnly: true)
        }
        hub.update("t3", state: .online, threads: (0..<24).map { agent(.idle, "t\($0)") }, waiting: [])
        hub.update(
            "other", state: .online, threads: (0..<20).map { agent(.waiting, "h\($0)") },
            waiting: (0..<16).map { item("r\($0)", "h\($0)", 40 - $0) })
        #expect(hub.state.threads.count == 24 && hub.state.threads.prefix(20).allSatisfy { $0.status == .waiting })
        #expect(hub.state.waiting.count == 16 && hub.state.waiting.first?.requestId == "r15")
        hub.update("t3", state: .online, threads: [agent(.waiting, "t")], waiting: [item("new", "t", 49), item("old", "t", 0)])
        // Those of T3 are always there, even if they are newer: they are the only ones that can be answered.
        #expect(hub.state.waiting.count == 16 && hub.state.waiting.first?.requestId == "old")
        #expect(hub.state.waiting.last?.requestId == "new")
        // The same goes for its thread, even if the waiting ones of another program fill the list.
        hub.update("other", state: .online, threads: (0..<24).map { agent(.waiting, "h\($0)", since: "2026-12-25T12:00:00.000Z") }, waiting: [])
        #expect(hub.state.threads.count == 24 && hub.state.threads.contains { $0.id == "t" } && hub.state.waiting.count == 2)
    }

    @Test func `a program that drops does not hide the others, but if they are empty it shows`() async throws {
        let hub = hub(dropGrace: .milliseconds(60))
        #expect(hub.state.source == .offline && hub.state.sourceName == "T3 Code")
        hub.update("other", state: .online, threads: [], waiting: [])
        // T3 hasn't responded yet: "no agents" would not be true.
        #expect(hub.state.source == .offline && hub.state.sourceName == "T3 Code")
        hub.update("t3", state: .online, threads: [agent(.waiting, "t1")], waiting: [AnswerCheckTests.approval()])
        #expect(hub.state.source == .online && hub.state.sourceName == nil)
        hub.setState(.offline, of: "t3")
        #expect(hub.state.source == .offline && hub.state.threads.map(\.id) == ["t1"])
        #expect(hub.state.sourceName == "T3 Code")
        hub.update("other", state: .online, threads: [agent(.running, "h")], waiting: [])
        #expect(hub.state.source == .online && hub.state.waiting.count == 1 && hub.state.sourceName == nil)
        #expect(hub.source(of: .request("r1"))?.isOnline == false)
        hub.update("other", state: .online, threads: [], waiting: [])
        #expect(hub.state.source == .offline && hub.state.threads.map(\.id) == ["t1"])
        hub.setState(.revoked, of: "t3")
        #expect(hub.state.source == .unpaired && hub.state.sourceName == "T3 Code")
        hub.setState(.incompatible, of: "t3")
        #expect(hub.state.source == .offline)

        // The same goes the other way round.
        hub.update("t3", state: .online, threads: [], waiting: [])
        hub.update("other", state: .online, threads: [agent(.running, "h")], waiting: [])
        hub.setState(.offline, of: "other")
        #expect(hub.state.source == .offline && hub.state.sourceName == "Other" && hub.state.threads.map(\.id) == ["h"])
    }

    @Test func `only what the user has connected counts`() {
        let hub = Hub(sources: [.t3, .other, .third], dropGrace: .seconds(10))
        for id in ["t3", "other", "third"] { hub.setState(.notConnected, of: id) }
        // There is no program to name.
        #expect(hub.state == KnobState(source: .unpaired, threads: [], waiting: []))
        hub.update("third", state: .online, threads: [], waiting: [])
        // T3 is disconnected: it is not true that it isn't responding.
        #expect(hub.state == KnobState(source: .online, threads: [], waiting: []))
        hub.update("third", state: .online, threads: [agent(.running, "h")], waiting: [])
        #expect(hub.state.threads.map(\.origin) == [nil])
        hub.update("t3", state: .online, threads: [agent(.waiting, "t1")], waiting: [AnswerCheckTests.approval()])
        #expect(hub.state.threads.map(\.origin) == ["T3", "Third"])
        // The user asked for it: it disappears at once, without the wait of a program that dropped.
        hub.setState(.notConnected, of: "t3")
        #expect(hub.state.threads.map(\.id) == ["h"] && hub.state.waiting.isEmpty && hub.state.source == .online)
        #expect(hub.source(of: .request("r1")) == nil)
    }

    @Test func `a closed program, on its own, is not a problem`() async throws {
        let hub = Hub(sources: [.other], dropGrace: .milliseconds(40))
        hub.setState(.notRunning, of: "other")
        #expect(hub.state == KnobState(source: .online, threads: [], waiting: []))
        hub.update("other", state: .online, threads: [agent(.running, "h")], waiting: [])
        hub.setState(.notRunning, of: "other")
        // Maybe it is restarting: its agents are the last known ones, not the current ones.
        #expect(hub.state.source == .offline && hub.state.sourceName == "Other" && hub.state.threads.count == 1)
        // It doesn't come back: without it its agents aren't there either.
        try await until("no agents") { hub.state == KnobState(source: .online, threads: [], waiting: []) }
        hub.update("other", state: .online, threads: [], waiting: [])
        hub.setState(.notRunning, of: "other")
        #expect(hub.state.source == .online)
    }

    @Test func `after a real close a request sounds, even if it has the same id; after a restart it does not`() async throws {
        let hub = Hub(sources: [.third], dropGrace: .milliseconds(40))
        let listener = AlertCollector()
        hub.listen(listener)
        func ask() {
            let item = WaitingItem.approval(
                requestId: "third:a:3", threadId: "a", createdAt: nil, kind: "unknown", summary: "", options: [], readOnly: true)
            hub.update("third", state: .online, threads: [agent(.waiting, "a")], waiting: [item])
        }
        ask()
        hub.setState(.notRunning, of: "third")
        ask()
        #expect(listener.alerts.count == 1)
        hub.setState(.notRunning, of: "third")
        try await until("it has really closed") { hub.state.waiting.isEmpty }
        ask()
        #expect(listener.alerts.count == 2)
        // The same if it wasn't responding before.
        hub.setState(.offline, of: "third")
        try await Task.sleep(for: .milliseconds(80))
        #expect(hub.state.waiting.count == 1)
        hub.setState(.notRunning, of: "third")
        #expect(hub.state.waiting.isEmpty)
        ask()
        #expect(listener.alerts.count == 3)
    }

    @Test func `if there is no room, what can be answered stays, whatever the order of the programs`() {
        let hub = Hub(sources: [.third, .other, .t3])
        let many = (0..<24).map { agent(.waiting, "h\($0)", since: "2026-12-25T12:00:00.000Z") }
        let requests = many.map {
            WaitingItem.approval(
                requestId: "r\($0.id)", threadId: $0.id, createdAt: nil, kind: "unknown", summary: "", options: [], readOnly: true)
        }
        hub.update("third", state: .online, threads: many, waiting: Array(requests.prefix(16)))
        hub.update("t3", state: .online, threads: [agent(.waiting, "t1")], waiting: [AnswerCheckTests.approval()])
        #expect(hub.state.threads.count == 24 && hub.state.threads.contains { $0.id == "t1" })
        // The others have no date: they come later.
        #expect(hub.state.waiting.count == 16 && hub.state.waiting.first?.requestId == "r1")
    }

    @Test func `of a closed T3, what waits for the user stays, not who was working`() async throws {
        let hub = hub(dropGrace: .milliseconds(40))
        var finished = agent(.done, "finished")
        finished.unread = true
        hub.update(
            "t3", state: .online,
            threads: [
                agent(.waiting, "t1"), agent(.error, "failed"), finished, agent(.running, "working"), agent(.done, "seen"),
                agent(.idle, "idle"),
            ], waiting: [AnswerCheckTests.approval()])
        hub.update("other", state: .online, threads: [agent(.running, "h")], waiting: [])
        hub.setState(.offline, of: "t3")
        // For a few seconds it might come back.
        #expect(hub.state.threads.count == 7)
        try await until("without who was working") { hub.state.threads.map(\.id) == ["t1", "failed", "finished", "h"] }
        // If it disappeared, the knob would say "Already answered". An answer gets `offline`.
        #expect(hub.state.source == .online && hub.state.waiting.map(\.requestId) == ["r1"])
        #expect(hub.source(of: .request("r1"))?.isOnline == false)

        // Without the pairing T3 doesn't come back by itself: after a while the rest disappears too.
        hub.setState(.revoked, of: "t3")
        #expect(hub.state.source == .online && hub.state.threads.map(\.id) == ["h"])
    }

    @Test func `an access revoked while answering does not make the request disappear at once`() async throws {
        let hub = hub(dropGrace: .milliseconds(60))
        hub.update("t3", state: .online, threads: [agent(.waiting, "t1")], waiting: [AnswerCheckTests.approval()])
        hub.update("other", state: .online, threads: [agent(.running, "h")], waiting: [])
        hub.setState(.offline, of: "t3")
        hub.setState(.revoked, of: "t3")
        #expect(hub.state.waiting.count == 1 && hub.source(of: .request("r1"))?.isOnline == false)
        try await until("then it disappears") { hub.state.waiting.isEmpty }
        #expect(hub.state.source == .online)
        // T3 must be connected again and the other one closes: the knob must say the former.
        hub.setState(.notRunning, of: "other")
        #expect(hub.state.source == .unpaired && hub.state.sourceName == "T3 Code")
        #expect(Set(hub.state.threads.map(\.id)) == ["h", "t1"])
    }

    @Test func `a program without all the permissions shows nothing, not even for a moment, and the others stay`() {
        let hub = hub(dropGrace: .seconds(60))
        hub.update("t3", state: .online, threads: [agent(.waiting, "t1")], waiting: [AnswerCheckTests.approval()])
        hub.update("other", state: .online, threads: [agent(.running, "h")], waiting: [])
        hub.setState(.incomplete, of: "t3")
        #expect(hub.state.source == .online && hub.state.threads.map(\.id) == ["h"] && hub.state.waiting.isEmpty)
        #expect(hub.state.threads.map(\.origin) == [nil] && hub.source(of: .request("r1")) == nil)
        // If the other one has nothing to show, the knob says what is missing. A closed T3 is another matter.
        hub.update("other", state: .online, threads: [], waiting: [])
        #expect(hub.state == KnobState(source: .unpaired, sourceName: "T3 Code", threads: [], waiting: []))
        hub.setState(.offline, of: "t3")
        #expect(hub.state.source == .offline)
    }

    @Test func `a T3 restart fits within the wait`() {
        var retry = Retry()
        let attempts = (1...4).map { _ in retry.delay(afterSessionStartedAt: .now) }
        #expect(attempts.reduce(.zero, +) < Hub.defaultDropGrace)
    }

    @Test func `a run that did not fit in the list still alerts when it finishes`() async throws {
        let hub = Hub(sources: [.t3, .other], outcomeDelay: .milliseconds(10))
        let listener = AlertCollector()
        hub.listen(listener)
        let recent = (0..<24).map { agent(.running, "h\($0)", since: "2026-12-25T09:00:00.000Z") }
        hub.update("other", state: .online, threads: recent, waiting: [])
        hub.update("t3", state: .online, threads: [agent(.running, "b", since: "2026-12-25T08:00:00.000Z")], waiting: [])
        #expect(!hub.state.threads.contains { $0.id == "b" })
        var finished = agent(.done, "b", since: "2026-12-25T10:00:00.000Z")
        finished.unread = true
        hub.update("t3", state: .online, threads: [finished], waiting: [])
        try await until("end of the run") { listener.alerts.map(\.threadId) == ["b"] }
    }

    @Test func `the origin is given only if more than one program is visible, but then for all of them`() async throws {
        let hub = hub(dropGrace: .milliseconds(30))
        hub.update("other", state: .online, threads: [agent(.running, "h")], waiting: [])
        #expect(hub.state.threads.map(\.origin) == [nil])
        // T3 is active even if it has no agents.
        hub.update("t3", state: .online, threads: [], waiting: [])
        #expect(hub.state.threads.map(\.origin) == ["Other"])
        hub.update("t3", state: .online, threads: [agent(.idle, "t1")], waiting: [])
        #expect(hub.state.threads.map(\.origin) == ["Other", "T3"])
        hub.setState(.offline, of: "t3")
        #expect(hub.state.threads.map(\.origin) == ["Other", "T3"])
        try await until("T3 is really closed") { hub.state.threads.map(\.origin) == [nil] }
    }

    /// The knob writes "agent · program": when they say the same thing the program is enough.
    @Test(arguments: [
        ("Codex", "codex", ""), ("Claude Code", "claude", ""), ("Claude", "claude", ""), ("T3", "codex", "codex"),
        ("T3", "claude", "claude"), ("Claudette", "claude", "claude"), ("My Codex", "codex", "codex"),
    ])
    func `if the program already names the agent the name is not repeated`(origin: String, provider: String, shown: String) {
        let program = SourceTraits(id: "new", name: "Another name", shortName: origin, connection: .localSocket)
        let hub = Hub(sources: [program, .third])
        var working = agent(.running, "a")
        working.provider = provider
        hub.update("new", state: .online, threads: [working], waiting: [])
        hub.setState(.notConnected, of: "third")
        // On its own it has no origin: the agent is written.
        #expect(hub.state.threads.map(\.provider) == [provider] && hub.state.threads.map(\.origin) == [nil])
        hub.update("third", state: .online, threads: [agent(.idle, "b")], waiting: [])
        #expect(hub.state.threads.map(\.provider) == [shown, "claude"] && hub.state.threads.map(\.origin) == [origin, "Third"])
    }

    @Test func `another program that is closed or disconnected does not affect T3's state`() {
        for absence in [SourceState.notRunning, .notConnected] {
            let hub = hub()
            for state in [SourceState.online, .revoked, .offline] {
                hub.update("t3", state: .online, threads: [agent(.idle, "a")], waiting: [])
                hub.setState(.notConnected, of: "other")
                if state != .online { hub.setState(state, of: "t3") }
                let alone = hub.state
                hub.setState(absence, of: "other")
                #expect(hub.state == alone && alone.threads.count == 1)
                #expect(alone.source == (state == .online ? .online : state == .revoked ? .unpaired : .offline))
            }
        }
    }

    @Test func `a source that comes back does not sound again, but says what has finished in the meantime`() async throws {
        let hub = Hub(sources: [.t3, .other], outcomeDelay: .milliseconds(10), dropGrace: .milliseconds(20))
        let listener = AlertCollector()
        hub.listen(listener)
        hub.update("other", state: .online, threads: [agent(.running, "h")], waiting: [])
        hub.update(
            "t3", state: .online, threads: [agent(.waiting, "t1"), agent(.running, "b")], waiting: [AnswerCheckTests.approval()])
        #expect(listener.alerts.map(\.kind) == [.approval])
        hub.setState(.offline, of: "t3")
        // Who was working disappears, the request stays.
        try await until("T3 closed") { hub.state.threads.map(\.id) == ["t1", "h"] }
        var finished = agent(.done, "b")
        finished.unread = true
        hub.update("t3", state: .online, threads: [agent(.waiting, "t1"), finished], waiting: [AnswerCheckTests.approval()])
        try await until("end of the run") { listener.alerts.count == 2 }
        #expect(listener.alerts.map(\.kind) == [.approval, .done] && listener.alerts.last?.threadId == "b")
    }

    @Test func `a confirmation to a T3 that has dropped says it is offline, not that the request is resolved`() async throws {
        let hub = hub(dropGrace: .milliseconds(10))
        let records = Collector<AnswerRecord>()
        let t3 = T3Source(store: FileConfigStore(url: temporaryConfig()), url: "http://127.0.0.1:9", log: { _ in })
        let desk = AnswerDesk(hub: hub, source: { $0 == "t3" ? t3 : nil }, onAnswer: records.add)
        hub.update("other", state: .online, threads: [agent(.running, "h")], waiting: [])
        var working = agent(.running, "working")
        working.stopId = "turn"
        hub.update(
            "t3", state: .online, threads: [agent(.waiting, "t1"), working], waiting: [AnswerCheckTests.approval()])
        hub.setState(.offline, of: "t3")
        try await until("without who was working") { hub.state.threads.map(\.id) == ["t1", "h"] }
        var origins: [String?] = []
        let knob = AnswerDesk.Knob(send: { origins.append($2) }, sendState: {})
        let answer = KnobAnswer(requestId: "r1", threadId: "t1", revision: "a", choice: .decision("accept"))
        desk.receive(.answer(answer), from: knob)
        desk.receive(.stop(KnobStop(threadId: "working", stopId: "turn")), from: knob)
        #expect(records.all.map(\.outcome) == [.offline, .offline])
        // The knob doesn't otherwise know which program it is.
        #expect(origins == ["T3", "T3"])
    }
}

@BridgeActor
final class AlertCollector: HubListener {
    var alerts: [KnobAlert] = []
    var states = 0
    func stateChanged(_ state: KnobState) { states += 1 }
    func alert(_ alert: KnobAlert) -> Bool {
        alerts.append(alert)
        return true
    }
}
