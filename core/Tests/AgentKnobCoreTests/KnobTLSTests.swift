import Foundation
import NIOSSL
import Testing

@testable import AgentKnobCore

/// The encrypted connection as seen by someone on the network: whoever doesn't have the key can't get
/// in, can't pass for the bridge, reads nothing and gains nothing by replaying what they recorded.
@Suite(.timeLimit(.minutes(1)))
@BridgeActor
struct KnobTLSTests {
    private let secretTitle = "title-nobody-should-read"
    private let respond = #"{"type":"respond","requestId":"r1","threadId":"t1","decision":"accept"}"#

    private func hub() -> Hub {
        let hub = Hub()
        hub.update("t3", state: .online, threads: [thread(.running, title: secretTitle)], waiting: [])
        return hub
    }

    @Test func `the bridge rejects whoever does not have the key`() async throws {
        let log = Collector<String>()
        try await withServer(hub(), log: log.add) { server in
            await #expect(throws: (any Error).self) { try await TestKnob(port: server.port, key: otherKey) }
            // An unencrypted connection is never accepted.
            await #expect(throws: (any Error).self) {
                try await WebSocketConnection.open(URL(string: "ws://[::1]:\(server.port)")!)
            }
            // A connection that is encrypted but without a key, like that of a browser.
            var browser = TLSConfiguration.makeClientConfiguration()
            browser.certificateVerification = .none
            let context = try NIOSSLContext(configuration: browser)
            await #expect(throws: (any Error).self) {
                try await WebSocketConnection.open(URL(string: "wss://[::1]:\(server.port)")!, tls: context)
            }
            try await until("the reasons in the log") { log.all.count == 3 }
            #expect(log.all.allSatisfy { $0.contains("rejected") })
            #expect(log.all[0].hasSuffix("wrong key"))
            #expect(log.all[1].hasSuffix("unencrypted connection"))
        }
    }

    @Test func `the knob rejects a false bridge`() async throws {
        let log = Collector<String>()
        try await withServer(hub(), key: otherKey, name: "false", log: log.add) { fake in
            await #expect(throws: (any Error).self) { try await TestKnob(port: fake.port) }
            try await until("the reason in the log") { !log.all.isEmpty }
            #expect(!log.all.contains { $0.contains("connected") })
        }
        // An unencrypted server.
        let plain = try await FakeT3()
        defer { plain.close() }
        await #expect(throws: (any Error).self) { try await TestKnob(port: plain.port, host: "127.0.0.1") }
        #expect(plain.requests.isEmpty)
    }

    @Test func `whoever records the traffic reads nothing and cannot replay it`() async throws {
        let log = Collector<String>()
        try await withServer(hub(), name: "name-of-the-mac", log: log.add) { server in
            let tap = try await Wiretap(target: server.port)
            defer { tap.close() }
            let knob = try await TestKnob(port: tap.port)
            try await until("hello and state") { knob.messages.count == 2 }
            try knob.send(respond)
            try await until("answer") { knob.messages.count == 3 }
            #expect(knob.messages[1].contains(secretTitle))
            #expect(knob.messages[2].contains("read_only"))

            let traffic = Data((tap.fromKnob + tap.fromBridge).joined())
            for text in [testKey, secretTitle, "name-of-the-mac", "hello", "respond", "Upgrade", #""type""#] {
                #expect(traffic.range(of: Data(text.utf8)) == nil, "\"\(text)\" can be read in the traffic")
            }
            // The key's label, on the other hand, is unencrypted: the test looks at the right bytes.
            #expect(traffic.range(of: Data("agent-knob".utf8)) != nil)

            // In the same connection: the last answer, replayed exactly as it was, makes the
            // connection drop.
            let conversation = tap.fromKnob
            tap.inject(try #require(conversation.last))
            try await until("connection dropped") { knob.closeCode != nil }
            #expect(knob.messages.count == 3)

            // In a new connection: the knob's whole conversation doesn't get past the
            // handshake.
            let answers = try await replay(conversation, to: server.port)
            #expect(Data(answers).range(of: Data("read_only".utf8)) == nil)
            #expect(log.all.filter { $0.hasPrefix("Knob connected") }.count == 1)
        }
    }

    @Test func `replacing the key disconnects whoever uses the old one, without restarting the bridge`() async throws {
        // A configuration without the knob key: the bridge creates it and leaves the rest as it is.
        let url = temporaryConfig()
        let files = FileManager.default
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let key = T3Credentials.PrivateKey(kty: "EC", crv: "P-256", x: "x", y: "y", d: "d")
        let t3 = T3Credentials(
            url: "http://t3", environmentId: "env", privateKey: key, accessToken: "token", expiresAt: 1)
        let credentials = try json(t3)
        try Data(#"{"t3":\#(credentials)}"#.utf8).write(to: url)
        let store = FileConfigStore(url: url)
        let first = try store.knobKey()
        #expect(KnobKey.isValid(first))
        #expect(try FileConfigStore(url: url).knobKey() == first)
        #expect(try store.credentials() == t3)

        var timing = KnobServer.Timing()
        timing.heartbeat = .milliseconds(150)
        try await withServer(hub(), key: first, currentKey: store.currentKnobKey, timing: timing) { server in
            let knob = try await TestKnob(port: server.port, key: first)
            try await until("connected") { knob.messages.count == 2 }

            // File missing for a moment: the key stays valid and no other is created in its place.
            let moved = url.appendingPathExtension("moved")
            try files.moveItem(at: url, to: moved)
            try await Task.sleep(for: .milliseconds(400))
            #expect(!files.fileExists(atPath: url.path) && knob.closeCode == nil)
            try files.moveItem(at: moved, to: url)

            // As another process would do.
            try FileConfigStore(url: url).replaceKnobKey()
            try await until("disconnected") { knob.closeCode != nil }
            await #expect(throws: (any Error).self) { try await TestKnob(port: server.port, key: first) }

            #expect(try store.credentials() == t3)
            let renewed = try await TestKnob(port: server.port, key: store.knobKey())
            try await until("connected again") { renewed.messages.count == 2 }
        }
    }
}
