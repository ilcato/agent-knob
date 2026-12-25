import Foundation
import NIOCore
import NIOPosix
import Testing

@testable import AgentKnobCore

/// The whole bridge, against a fake T3 and a fake knob.
@Suite(.timeLimit(.minutes(1)))
@BridgeActor
struct BridgeTests {
    private let states = Collector<BridgeStatus>()
    private let log = Collector<String>()

    private var status: BridgeStatus? { states.all.last }

    /// A port that is free right now.
    private func freePort() async throws -> Int {
        let channel = try await occupy(port: 0)
        let port = channel.localAddress!.port!
        try await channel.close()
        return port
    }

    /// As the bridge does: otherwise the connections just closed would keep the port in use.
    private func occupy(port: Int) async throws -> any Channel {
        try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .bind(host: "::", port: port).get()
    }

    private func withBridge(
        store: any ConfigStore, port: Int, source: any AgentSource,
        _ body: @BridgeActor (KnobBridge) async throws -> Void
    ) async throws {
        let bridge = KnobBridge(store: store, port: port, name: "mac", sources: [source], log: log.add)
        let running = Task { try await bridge.run(onStatus: states.add) }
        do {
            try await body(bridge)
        } catch {
            running.cancel()
            throw error
        }
        running.cancel()
        _ = await running.result
    }

    @Test func `it pairs, follows the requests and reconnects`() async throws {
        let t3 = try await FakeT3()
        defer { t3.close() }
        let url = temporaryConfig()
        let store = FileConfigStore(url: url)
        let source = T3Source(store: store, url: t3.url, log: log.add)

        let rejected = await #expect(throws: ConnectionError.self) { try await source.connect(with: "WRONG") }
        #expect(rejected?.message == "T3 responded 401 (auth_invalid, invalid_credential)")
        try await source.connect(with: "CODE")
        // A single request, with the two permissions needed and no other, and a single name.
        #expect(t3.requests.last?.contains("scope=orchestration%3Aread%20orchestration%3Aoperate&client_label=agent-knob&") == true)
        #expect(t3.requests.filter { $0.contains("/oauth/token") }.count == 2)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        var expiring = try #require(try store.credentials())
        #expect(expiring.accessToken.hasPrefix("token-") && expiring.missingPermissions.isEmpty)

        expiring.expiresAt = Date().timeIntervalSince1970 * 1000
        try store.save(expiring)
        _ = try store.knobKey()
        // Key changed by another process: the token renewal must not put the old one back.
        let other = FileConfigStore(url: url)
        try other.replaceKnobKey()
        let key = try other.knobKey()

        try await withBridge(store: store, port: 0, source: source) { bridge in
            try await until("connected") { bridge.hub.state.source == .online }
            #expect(try other.knobKey() == key)
            #expect(try #require(try other.credentials()).expiresAt > expiring.expiresAt)
            #expect(t3.subscriptionOptions == #"["omitOlderSettled": true]"#)
            #expect(
                bridge.hub.state.threads == [
                    ThreadSummary(id: "t1", project: "shop", title: "Login", provider: "claude", status: .running)
                ])

            // A partial list updates only the projects: the threads stay.
            t3.push(
                #"{"kind":"snapshot","snapshot":{"projects":[{"id":"p1","title":"store"}],"threads":[]},"resolvedRepositoryIdentityRoots":["/shop"]}"#
            )
            try await until("partial list") { bridge.hub.state.threads.first?.project != "shop" }
            #expect(bridge.hub.state.threads.first?.project == "store")

            t3.ask(FakeT3.approval())
            try await until("request") { bridge.hub.state.waiting.count == 1 }
            #expect(bridge.hub.state.threads.first?.status == .waiting)
            let item = try #require(bridge.hub.state.waiting.first)
            #expect(item.type == .approval && item.summary == "pnpm test" && item.readOnly == nil && item.revision != nil)
            try await until("acknowledgments to T3") { t3.acks == 3 }

            // An emoji cut in half by JavaScript must not make the update get lost.
            let cut = FakeT3.thread(isPending: false, title: #"Login \ud83d"#)
            t3.push(#"{"kind":"thread.updated","sequence":3,"location":"active","thread":\#(cut)}"#)
            try await until("request resolved") { bridge.hub.state.waiting.isEmpty }
            #expect(bridge.hub.state.threads.first?.title == "Login \u{FFFD}")

            t3.drop()
            try await until("disconnected") { bridge.hub.state.source == .offline }
            #expect(bridge.hub.state.threads.count == 1)
            #expect(status?.sources.first?.state == .offline && status?.agents == nil)
            try await until("connected again") { bridge.hub.state.source == .online }

            t3.push(#"{"kind":"thread.removed","threadId":"t1"}"#)
            try await until("thread removed") { bridge.hub.state.threads.isEmpty }
        }
    }

    @Test func `in demo mode it reports source and agents; if it stops, it disconnects the knob and frees the port`()
        async throws
    {
        let port = try await freePort()
        let store = FileConfigStore(url: temporaryConfig())
        var knob: TestKnob?
        try await withBridge(store: store, port: port, source: DemoSource()) { _ in
            try await until("agents") { status?.agents?.running == 2 }
            #expect(status?.knobs == 0)
            #expect(status?.sources == [.init(SourceTraits(id: "demo", name: "Demo"), state: .demo)])
            #expect(status?.agents == AgentCounts(running: 2, idle: 1))
            knob = try await TestKnob(port: port, key: store.knobKey())
            try await until("knob connected") { status?.knobs == 1 }
        }
        try await until("knob disconnected") { knob?.closeCode != nil }
        #expect(status?.knobs == 0)
        try await occupy(port: port).close()
    }

    @Test func `T3 connects with a code, disconnects and reconnects`() async throws {
        let t3 = try await FakeT3()
        defer { t3.close() }
        let store = FileConfigStore(url: temporaryConfig())
        let source = T3Source(store: store, url: t3.url, log: log.add)
        var state: SourceState? { status?.sources.first?.state }
        try await withBridge(store: store, port: 0, source: source) { bridge in
            try await until("not connected") { state == .notConnected }
            #expect(status?.agents == nil && status?.sources.first?.traits == .t3)
            #expect(bridge.hub.state == KnobState(source: .unpaired, threads: [], waiting: []))
            #expect(await bridge.connect("t3") == .invalid)
            #expect(await bridge.connect("t3", with: " ") == .invalid)
            #expect(await bridge.connect("t3", with: "WRONG") == .rejected)
            #expect(await bridge.connect("t3", with: "http://127.0.0.1:9/pair#token=CODE") == .unreachable)
            #expect(await bridge.connect("t3", with: "CODE") == nil)
            try await until("connected") { state == .online && bridge.hub.state.threads.count == 1 }

            // It forgets the credentials and closes the connection.
            try bridge.disconnect("t3")
            #expect(try store.credentials() == nil)
            try await until("disconnected") { state == .notConnected }
            #expect(bridge.hub.state == KnobState(source: .unpaired, threads: [], waiting: []))
            try await until("connection closed") { !t3.isOpen }
            // A change on its way does not bring it back out.
            try await Task.sleep(for: .milliseconds(300))
            #expect(state == .notConnected && bridge.hub.state.threads.isEmpty)

            #expect(await bridge.connect("t3", with: "CODE") == nil)
            try await until("connected once more") { bridge.hub.state.threads.count == 1 }
            #expect(!log.all.contains { $0.contains("CODE") || $0.contains("WRONG") })
        }
    }

    /// T3 grants what the code has: with a single permission it gives a valid token, but that is not enough.
    @Test(arguments: [
        ("READ-ONLY", ["orchestration:operate"], true), ("ANSWERS-ONLY", ["orchestration:read"], true),
        // Neither of the two: T3 refuses and creates no access.
        ("OTHER", ["orchestration:read", "orchestration:operate"], false),
    ] as [(String, [String], Bool)])
    func `a code without all the permissions is an error, says which one is missing and changes nothing`(
        code: String, missing: [String], leavesClient: Bool
    ) async throws {
        let t3 = try await FakeT3()
        defer { t3.close() }
        let store = FileConfigStore(url: temporaryConfig())
        let source = T3Source(store: store, url: t3.url, log: log.add)
        try await withBridge(store: store, port: 0, source: source) { bridge in
            try await until("not connected") { status?.sources.first?.state == .notConnected }
            #expect(await bridge.connect("t3", with: code) == .missingPermissions(missing, leavesClient: leavesClient))
            try await Task.sleep(for: .milliseconds(100))
            #expect(try store.credentials() == nil && status?.sources.first?.state == .notConnected && !t3.isOpen)

            // A connection that was already there stays as it was, and keeps working.
            #expect(await bridge.connect("t3", with: "CODE") == nil)
            try await until("connected") { bridge.hub.state.threads.count == 1 }
            let before = try store.credentials()
            #expect(await bridge.connect("t3", with: code) == .missingPermissions(missing, leavesClient: leavesClient))
            #expect(try store.credentials() == before && status?.sources.first?.state == .online && t3.isOpen)
            #expect(!log.all.contains { $0.contains(code) })
        }
    }

    @Test func `a renewal that finishes late does not put back what was removed or replaced`() async throws {
        let t3 = try await FakeT3()
        defer { t3.close() }
        let store = FileConfigStore(url: temporaryConfig())
        let source = T3Source(store: store, url: t3.url, log: log.add)
        try await source.connect(with: "CODE")
        let first = try #require(try store.credentials())
        var renewed = first
        renewed.accessToken = "renewed"
        try await source.connect(with: "CODE")
        let second = try store.credentials()
        #expect(try second != first && !store.replace(first, with: renewed) && store.credentials() == second)
        try source.disconnect()
        #expect(try !store.replace(#require(second), with: renewed) && store.credentials() == nil)
    }

    @Test func `credentials without the permissions count as incomplete until T3 is connected again`() async throws {
        let t3 = try await FakeT3()
        defer { t3.close() }
        let url = temporaryConfig()
        let access = """
            {"url":"\(t3.url)","environmentId":"env","privateKey":{"kty":"EC","crv":"P-256","x":"x","y":"y","d":"d"},
            "accessToken":"incomplete","expiresAt":1800000000000}
            """
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"knobPsk":"\#(testKey)","t3":\#(access)}"#.utf8).write(to: url)
        let store = FileConfigStore(url: url)
        let source = T3Source(store: store, url: t3.url, log: log.add)
        try await withBridge(store: store, port: 0, source: source) { bridge in
            try await until("incomplete") { status?.sources.first?.state == .incomplete }
            #expect(bridge.hub.state.sourceName == "T3 Code" && t3.requests.isEmpty)
            #expect(await bridge.connect("t3", with: "READ-ONLY") != nil)
            #expect(try store.credentials()?.accessToken == "incomplete")
            #expect(await bridge.connect("t3", with: "CODE") == nil)
            try await until("connected") { bridge.hub.state.threads.count == 1 }
            #expect(try store.credentials()?.missingPermissions.isEmpty == true)
        }
    }

    @Test func `a T3 that no longer recognizes the bridge must be connected again, or disconnected`() async throws {
        let t3 = try await FakeT3()
        defer { t3.close() }
        let store = FileConfigStore(url: temporaryConfig())
        let source = T3Source(store: store, url: t3.url, log: log.add)
        try await source.connect(with: "CODE")
        func moveElsewhere() throws {
            var other = try #require(try store.credentials())
            other.environmentId = "another T3"
            try store.save(other)
        }
        try moveElsewhere()
        try await withBridge(store: store, port: 0, source: source) { bridge in
            try await until("it does not recognize it") { status?.sources.first?.state == .revoked }
            // The knob says which program, because the user had connected it.
            #expect(bridge.hub.state == KnobState(source: .unpaired, sourceName: "T3 Code", threads: [], waiting: []))
            #expect(await bridge.connect("t3", with: "CODE") == nil)
            try await until("connected") { status?.sources.first?.state == .online }
            try moveElsewhere()
            t3.drop()
            try await until("again it does not") { status?.sources.first?.state == .revoked }
            try bridge.disconnect("t3")
            try await until("disconnected") { status?.sources.first?.state == .notConnected }
            #expect(bridge.hub.state.sourceName == nil)
        }
    }

    @Test func `a code still on its way does not reconnect T3 after the user has disconnected it`() async throws {
        let t3 = try await FakeT3()
        defer { t3.close() }
        let store = FileConfigStore(url: temporaryConfig())
        let source = T3Source(store: store, url: t3.url, log: log.add)
        try await source.connect(with: "CODE")
        try await withBridge(store: store, port: 0, source: source) { bridge in
            try await until("connected") { bridge.hub.state.source == .online }
            t3.delayTokens(by: .milliseconds(150))
            async let connected = bridge.connect("t3", with: "CODE")
            let before = t3.requests.count
            try await until("code sent") { t3.requests.count >= before + 2 }
            try bridge.disconnect("t3")
            let outcome = await connected
            #expect(outcome == .failed)
            #expect(try store.credentials() == nil)
            try await until("disconnected") { status?.sources.first?.state == .notConnected }
        }
    }

    @Test func `if the credentials cannot be removed, it says so and stays connected`() async throws {
        let t3 = try await FakeT3()
        defer { t3.close() }
        let store = StubbornStore(FileConfigStore(url: temporaryConfig()))
        let source = T3Source(store: store, url: t3.url, log: log.add)
        try await source.connect(with: "CODE")
        try await withBridge(store: store, port: 0, source: source) { bridge in
            try await until("connected") { bridge.hub.state.source == .online }
            #expect(throws: CocoaError.self) { try bridge.disconnect("t3") }
            try await Task.sleep(for: .milliseconds(100))
            #expect(status?.sources.first?.state == .online && bridge.hub.state.threads.count == 1)
        }
    }

    @Test func `it does not use a T3 with a different protocol`() async throws {
        let t3 = try await FakeT3(protocolVersion: 3)
        defer { t3.close() }
        let store = FileConfigStore(url: temporaryConfig())
        let source = T3Source(store: store, url: t3.url, log: log.add)
        let error = await #expect(throws: ConnectionError.self) { try await source.connect(with: "CODE") }
        #expect(error?.problem == .incompatible)
        // The code was not used up.
        #expect(!t3.requests.contains { $0.contains("oauth") })
    }

    @Test func `if the port is in use it says so`() async throws {
        let other = try await occupy(port: 0)
        defer { other.close(promise: nil) }
        let port = other.localAddress!.port!
        let bridge = KnobBridge(
            store: FileConfigStore(url: temporaryConfig()), port: port, name: "mac", sources: [DemoSource()],
            log: log.add)
        let error = await #expect(throws: BridgeError.self) { try await bridge.run() }
        guard case .portInUse(port) = error else {
            Issue.record("different error: \(String(describing: error))")
            return
        }
    }

    @Test func `an agent that is done and has already been looked at counts as idle`() {
        let counts = AgentCounts([thread(.done), thread(.done, unread: true), thread(.idle), thread(.waiting)])
        #expect(counts == AgentCounts(waiting: 1, idle: 2, done: 1))
    }
}

/// A Keychain that does not let entries be deleted.
private struct StubbornStore: ConfigStore {
    let store: FileConfigStore
    init(_ store: FileConfigStore) { self.store = store }
    func knobKey() throws -> String { try store.knobKey() }
    func currentKnobKey() -> String? { store.currentKnobKey() }
    func replaceKnobKey() throws { try store.replaceKnobKey() }
    func credentials() throws -> T3Credentials? { try store.credentials() }
    func save(_ credentials: T3Credentials) throws { try store.save(credentials) }
    func replace(_ current: T3Credentials, with renewed: T3Credentials) throws -> Bool {
        try store.replace(current, with: renewed)
    }
    func removeCredentials() throws { throw CocoaError(.fileWriteNoPermission) }
}
