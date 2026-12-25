import Foundation
import OrderedCollections
import Testing

@testable import AgentKnobCore

struct TranslationTests {
    private static let now = ISODate.milliseconds("2026-12-24T18:00:00Z")

    private func thread(_ id: String, _ change: (inout T3Thread) -> Void = { _ in }) -> T3Thread {
        var thread = T3Thread(
            id: id, projectId: "p1", title: "Title \(id)", providerInstanceId: "claudeAgent", status: "idle",
            lineage: .init(), updatedAt: "2026-12-24T17:00:00Z")
        change(&thread)
        return thread
    }

    private func pending(_ id: String, _ kind: String = "command") -> T3Thread.PendingRequest {
        .init(id: id, kind: kind, createdAt: "2026-12-24T17:42:00Z")
    }

    /// The requests as T3 sends them.
    private func requests(_ json: String) throws -> T3Requests {
        try JSONDecoder().decode(T3Requests.self, from: Data(json.utf8))
    }

    private func request(_ id: String, _ kind: String = "command", status: String = "pending") -> String {
        #"{"id":"\#(id)","kind":"\#(kind)","status":"\#(status)","createdAt":"2026-12-24T17:42:00Z"}"#
    }

    private func translate(
        _ threads: [T3Thread], _ details: [String: T3Requests] = [:], home: String = ""
    ) -> (threads: [ThreadSummary], waiting: [WaitingItem]) {
        Translation.translate(
            threads: OrderedDictionary(uniqueKeysWithValues: threads.map { ($0.id, $0) }),
            projects: ["p1": T3Project(id: "p1", title: "shop")], details: details, now: Self.now, home: home)
    }

    @Test func `it works out the state of every thread`() {
        func completed(_ id: String, visitedAt: String?, status: String = "completed") -> T3Thread {
            thread(id) {
                $0.status = status
                $0.latestRunCompletedAt = "2026-12-24T16:00:00Z"
                $0.lastVisitedAt = visitedAt
            }
        }
        let shown = translate([
            thread("idle"),
            thread("working") { $0.status = "running" },
            completed("seen", visitedAt: "2026-12-24T16:30:00Z"),
            completed("unseen", visitedAt: "2026-12-24T15:00:00Z"),
            thread("failed") { $0.status = "failed" },
            completed("interrupted", visitedAt: nil, status: "interrupted"),
            thread("waiting") {
                $0.status = "running"
                $0.pendingRuntimeRequest = pending("r1")
            },
        ]).threads
        #expect(
            Dictionary(uniqueKeysWithValues: shown.map { ($0.id, $0.status) }) == [
                "waiting": .waiting, "failed": .error, "unseen": .done, "working": .running,
                "idle": .idle, "seen": .done, "interrupted": .idle,
            ])
        #expect(shown.map(\.id).prefix(4) == ["waiting", "failed", "unseen", "working"])
        #expect(shown.filter { $0.unread == true }.map(\.id) == ["unseen"])
    }

    @Test func `it accompanies the state with duration, message and error`() throws {
        let shown = translate([
            thread("finished") {
                $0.status = "completed"
                $0.latestRunStartedAt = "2026-12-24T16:00:00Z"
                $0.latestRunCompletedAt = "2026-12-24T16:12:00Z"
                $0.lastVisitedAt = "2026-12-24T15:00:00Z"
                $0.latestVisibleMessage = .init(role: "assistant", text: "Added\n the tests.")
            },
            thread("failed") {
                $0.status = "failed"
                $0.lastError = "Usage limit reached"
            },
            thread("active") {
                $0.status = "running"
                $0.activityRunStartedAt = "2026-12-24T17:00:00Z"
            },
        ]).threads
        let byId = Dictionary(uniqueKeysWithValues: shown.map { ($0.id, $0) })
        let finished = try #require(byId["finished"])
        #expect(finished.durationMs == 12 * 60_000)
        #expect(finished.lastMessage == "Added the tests.")
        #expect(finished.since == "2026-12-24T16:12:00Z")
        #expect(byId["failed"]?.statusDetail == "Usage limit reached")
        #expect(byId["active"]?.since == "2026-12-24T17:00:00Z")
        #expect(byId["active"]?.lastMessage == nil)
    }

    @Test func `it shortens the home folder in paths`() throws {
        let item = try requests(
            #"{"runtimeRequests":[\#(request("r1", "file-change"))],"turnItems":[{"type":"approval_request","requestId":"r1","prompt":"/Users/me/api/main.go"}]}"#
        )
        let waiting = translate(
            [thread("t1") { $0.pendingRuntimeRequest = pending("r1", "file-change") }], ["t1": item],
            home: "/Users/me"
        ).waiting
        #expect(waiting.first?.summary == "~/api/main.go")
    }

    @Test func `it hides archived, settled and snoozed threads and subagents`() {
        let shown = translate([
            thread("visible"),
            thread("archived") { $0.archivedAt = "2026-12-24T10:00:00Z" },
            thread("closed") { $0.settledOverride = "settled" },
            thread("snoozed") { $0.snoozedUntil = "2026-12-25T09:00:00Z" },
            thread("child") {
                $0.lineage = .init(parentThreadId: "visible", relationshipToParent: "subagent")
            },
        ]).threads
        #expect(shown.map(\.id) == ["visible"])
    }

    @Test func `it translates an approval with the agent's options`() throws {
        let details = try requests(
            """
            {"runtimeRequests":[\(request("r0", status: "resolved")),\(request("r1"))],"turnItems":[
            {"type":"approval_request","requestId":"r1","prompt":"rm -rf build\\nls","options":[
            {"decision":"accept","label":"Allow"},
            {"decision":"acceptAlways","label":"Always","warning":"All commands"}]}]}
            """)
        let waiting = translate([thread("t1") { $0.pendingRuntimeRequest = pending("r1") }], ["t1": details])
            .waiting
        #expect(waiting.count == 1)
        #expect(
            object(try json(#require(waiting.first)))
                == object(
                    """
                    {"type":"approval","requestId":"r1","threadId":"t1","kind":"command",
                    "summary":"rm -rf build","detail":"rm -rf build\\nls","options":[
                    {"label":"Allow","decision":"accept"},
                    {"label":"Always","decision":"acceptAlways","warning":"All commands"}],
                    "createdAt":"2026-12-24T17:42:00Z","readOnly":true}
                    """))
    }

    @Test func `a subagent's request appears on the parent thread`() throws {
        let child = thread("child") {
            $0.status = "running"
            $0.pendingRuntimeRequest = pending("r1", "user_input")
            $0.lineage = .init(parentThreadId: "parent", relationshipToParent: "subagent")
        }
        let details = try requests(
            """
            {"runtimeRequests":[\(request("r1", "user_input"))],"turnItems":[{"type":"user_input_request",
            "requestId":"r1","questions":[{"id":"q","header":"DB","question":"Which one?","options":[{"label":"A"}]}]}]}
            """)
        let shown = translate([thread("parent"), child], ["child": details])
        #expect(shown.threads.map(\.id) == ["parent"] && shown.threads.first?.status == .waiting)
        #expect(shown.waiting.first?.threadId == "parent" && shown.waiting.first?.type == .question)
    }

    @Test func `a command that is too long is flagged as truncated`() throws {
        let prompt = String(repeating: "x", count: KnobProtocol.Limits.longText + 1)
        let details = try requests(
            #"{"runtimeRequests":[\#(request("r1"))],"turnItems":[{"type":"approval_request","requestId":"r1","prompt":"\#(prompt)"}]}"#
        )
        let item = try #require(
            translate([thread("t1") { $0.pendingRuntimeRequest = pending("r1") }], ["t1": details]).waiting.first)
        #expect(item.truncated == true)
        #expect(item.detail?.unicodeScalars.count == KnobProtocol.Limits.longText)
        #expect(item.summary?.unicodeScalars.count == KnobProtocol.Limits.shortText)
        #expect(item.options?.count == 4)
    }

    @Test func `what the agent does not say stays without text: the knob writes it, in its own language`() throws {
        let details = try requests(
            #"{"runtimeRequests":[\#(request("r1")),\#(request("r2", "user_input"))],"turnItems":[]}"#)
        let waiting = translate([thread("t1") { $0.pendingRuntimeRequest = pending("r1") }], ["t1": details])
            .waiting
        try #require(waiting.count == 2)
        #expect(waiting[0].summary == "" && waiting[0].detail == nil)
        #expect(
            waiting[0].options
                == ["accept", "acceptForSession", "decline", "cancel"].map { ApprovalOption(decision: $0) })
        #expect(waiting[1].questions == [])
    }

    @Test func `the invisible characters of a command become readable`() {
        #expect(Texts.visible("a\u{202E}b\u{1B}[0m\tc\nd\r\ne\rf") == "a<U+202E>b<U+001B>[0m\tc\nd\ne<U+000D>f")
    }

    @Test(arguments: [
        ("claudeAgent", "claude"), ("claude_work", "claude"), ("codex", "codex"), ("codex_personal", "codex"),
    ])
    func `it reduces the instance to the agent's name`(instance: String, name: String) {
        #expect(Translation.providerName(instance) == name)
    }

    @Test func `only the current run can be stopped`() {
        func stopId(
            stopping: [String: String] = [:], _ change: (inout T3Thread) -> Void
        ) -> String? {
            let thread = thread("t1") {
                $0.status = "running"
                change(&$0)
            }
            return Translation.translate(
                threads: ["t1": thread], projects: [:], details: [:], now: 0, stopping: stopping
            ).threads.first?.stopId
        }
        let long = "run:" + String(repeating: "x", count: 500)
        #expect(stopId { $0.activeRunId = long }?.count == 32)
        #expect(stopId { _ in } == nil)
        #expect(stopId(stopping: ["t1": "a"]) { $0.activeRunId = "a" } == nil)
        #expect(stopId(stopping: ["t1": "a"]) { $0.activeRunId = "b" } == Translation.stopId(of: "b"))
        // It is waiting for an answer: it is answered, not stopped.
        #expect(stopId { ($0.activeRunId, $0.pendingRuntimeRequest) = ("a", pending("r1")) } == nil)
    }
}
