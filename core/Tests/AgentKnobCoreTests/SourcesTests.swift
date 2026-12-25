import Foundation
import Testing

@testable import AgentKnobCore

/// T3 together with a program that cannot be answered.
@Suite(.timeLimit(.minutes(1)))
@BridgeActor
struct SourcesTests {
    private let log = Collector<String>()
    private let answers = Collector<AnswerRecord>()

    /// Even if a source gave by mistake a request with options, or a run to stop.
    @Test func `what the knob confirms for a program that is only watched reaches nobody`() async throws {
        let t3 = try await FakeT3()
        defer { t3.close() }
        let store = FileConfigStore(url: temporaryConfig())
        let main = T3Source(store: store, url: t3.url, log: log.add)
        try await main.connect(with: "CODE")
        let other = FakeSource()
        #expect(!((other as any AgentSource) is any AnsweringSource) && !other.traits.isControllable)

        let bridge = KnobBridge(
            store: store, port: 0, name: "mac", sources: [main, other], log: log.add, onAnswer: answers.add)
        let running = Task { try await bridge.run() }
        defer { running.cancel() }
        try await until("T3 and the other one") { bridge.hub.state.threads.count == 1 && other.reporter != nil }

        var working = thread(.running, id: "other:2")
        working.stopId = "s"
        var item = WaitingItem.approval(
            requestId: "other:r", threadId: "other:1", createdAt: ISODate.now(), kind: "command", summary: "ls", detail: "ls",
            options: [.init(decision: "accept"), .init(decision: "decline")])
        item.revision = "v1"
        other.reporter?.publish(.online, threads: [thread(.waiting, id: "other:1"), working], waiting: [item])
        #expect(Set(bridge.hub.state.threads.map(\.origin)) == ["T3", "Other"])

        let port = try #require(log.all.compactMap { $0.firstMatch(of: #/port (\d+)/#).flatMap { Int($0.1) } }.last)
        let knob = try await TestKnob(port: port, key: store.knobKey())
        try await until("state") { knob.types.contains("state") }
        try knob.send(
            #"{"type":"respond","responseId":1,"requestId":"other:r","threadId":"other:1","revision":"v1","decision":"accept"}"#)
        try knob.send(#"{"type":"stop","responseId":2,"threadId":"other:2","stopId":"s"}"#)
        try await until("one outcome for each confirmation") { knob.types.filter { $0 == "result" }.count == 2 }
        let results = knob.messages.map(object).filter { $0["type"] as? String == "result" }
        #expect(results.allSatisfy { $0["ok"] as? Bool == false && $0["code"] as? String == "read_only" })
        #expect(answers.all.map(\.outcome) == [.readOnly, .readOnly])
        #expect(t3.commands.isEmpty)
    }
}
