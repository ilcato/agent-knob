import Foundation
import Testing

@testable import AgentKnobCore

@Suite(.timeLimit(.minutes(1)))
@BridgeActor
struct KnobServerTests {
    private func update(_ hub: Hub, _ status: ThreadStatus, waiting: [String] = []) {
        hub.update(
            "t3", state: .online, threads: [thread(status, unread: status == .done ? true : nil)],
            waiting: waiting.map {
                .question(requestId: $0, threadId: "t1", createdAt: "2026-12-24T17:42:00Z", questions: [])
            })
    }

    @Test func `the knob receives hello, state and alerts, once per request`() async throws {
        let hub = Hub(outcomeDelay: .milliseconds(10))
        try await withServer(hub) { server in
            // A request that arrived while no knob is connected: it sounds on connection.
            update(hub, .waiting, waiting: ["r1"])
            let knob = try await TestKnob(port: server.port)
            try await until("hello, state and alert") { knob.messages.count == 3 }
            update(hub, .running)
            update(hub, .done)
            try await until("done alert") { knob.messages.count == 6 }
            try knob.send(#"{"type":"respond","requestId":"r1","threadId":"t1","decision":"accept"}"#)
            try await until("outcome") { knob.types.last == "result" }
            let received = knob.messages.map(object).map { message in
                [message["type"], message["kind"] ?? message["code"]].compactMap { $0 as? String }
            }
            #expect(
                received == [
                    ["hello"], ["state"], ["alert", "question"], ["state"], ["state"], ["alert", "done"],
                    ["result", "read_only"],
                ])
            #expect(
                object(knob.messages[6]) == object(#"{"type":"result","requestId":"r1","ok":false,"code":"read_only"}"#))
        }
    }

    @Test func `a request already announced does not sound again, not even on another knob`() async throws {
        let hub = Hub()
        try await withServer(hub) { server in
            let first = try await TestKnob(port: server.port)
            try await until("connected") { first.messages.count == 2 }
            update(hub, .waiting, waiting: ["r1"])
            update(hub, .waiting, waiting: ["r1", "r2"])
            try await until("one alert per request") { first.types.filter { $0 == "alert" }.count == 2 }
            let second = try await TestKnob(port: server.port)
            try await until("the second one connected too") { second.messages.count == 2 }
            update(hub, .running, waiting: ["r1", "r2"])
            try await until("new state") { second.messages.count == 3 }
            #expect(second.types == ["hello", "state", "state"])
            #expect(first.types.filter { $0 == "alert" }.count == 2)
        }
    }

    @Test func `a finished run already looked at does not sound`() async throws {
        let hub = Hub(outcomeDelay: .milliseconds(30))
        try await withServer(hub) { server in
            let knob = try await TestKnob(port: server.port)
            update(hub, .running)
            update(hub, .done)
            hub.update("t3", state: .online, threads: [thread(.done)], waiting: [])
            try await Task.sleep(for: .milliseconds(100))
            #expect(!knob.types.contains("alert"))
        }
    }

    @Test(arguments: [
        (#"{"type":"hello","protocol":99,"device":"test","firmware":"0"}"#, 4426),
        (#"{"type":"respond"}"#, 4400),
        ("null", 4400),
    ])
    func `it rejects a different protocol and invalid messages`(hello: String, code: Int) async throws {
        try await withServer(Hub()) { server in
            let knob = try await TestKnob(port: server.port, hello: hello)
            try await until("close") { knob.closeCode != nil }
            #expect(knob.closeCode == code)
            #expect(knob.messages.isEmpty)
        }
    }

    @Test func `whoever does not say hello and whoever does not respond is disconnected`() async throws {
        var timing = KnobServer.Timing()
        timing.hello = .milliseconds(50)
        try await withServer(Hub(), timing: timing) { server in
            // A message that never arrives: the hello is sent only afterwards.
            let silent = try await WebSocketConnection.open(
                URL(string: "wss://[::1]:\(server.port)")!, tls: KnobTLS.clientContext(key: testKey))
            #expect(try await silent.receive { _ in } == 4400)
        }
        timing = .init()
        timing.heartbeat = .milliseconds(150)
        try await withServer(Hub(), timing: timing) { server in
            let knob = try await TestKnob(port: server.port)
            try await Task.sleep(for: .milliseconds(500))
            // It responds to pings: it stays connected.
            #expect(knob.closeCode == nil && knob.messages.count == 2)
        }
    }

    @Test func `the hello carries the computer's time`() throws {
        let zone = try #require(TimeZone(identifier: "Europe/Rome"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let now = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 18, minute: 30)))
        let hello = KnobServer.hello(from: "mac", at: now, in: zone)
        // Adding the offset gives the local time: it is what the knob does.
        let local = Date(timeIntervalSince1970: Double(hello.time + hello.utcOffsetMin * 60))
        calendar.timeZone = .gmt
        #expect(calendar.dateComponents([.hour, .minute], from: local) == DateComponents(hour: 18, minute: 30))
        #expect(
            object(try json(hello))
                == object(#"{"type":"hello","protocol":2,"bridge":"mac","time":1798133400,"utcOffsetMin":60}"#))
    }

    @Test(arguments: [
        "127.0.0.1", "::ffff:192.168.1.7", "100.101.1.1", "fe80::1%en0", "::1", "10.1.2.3", "172.31.0.1",
        "169.254.3.4", "fd00::7",
    ])
    func `it accepts local addresses`(address: String) {
        #expect(KnobServer.isLocalAddress(address))
    }

    @Test(arguments: [
        "8.8.8.8", "::ffff:1.1.1.1", "2606:4700::1111", "", "172.32.0.1", "100.128.0.1", "192.169.0.1", "::",
        "not-an-address",
    ])
    func `it rejects the others`(address: String) {
        #expect(!KnobServer.isLocalAddress(address))
    }

    @Test func `with several sources the ones that respond count, in order of importance`() async throws {
        let hub = Hub(sources: [.t3, SourceTraits(id: "other", name: "Other")], dropGrace: .milliseconds(30))
        hub.update("t3", state: .online, threads: [thread(.running, id: "a"), thread(.idle, id: "b")], waiting: [])
        hub.update("other", state: .online, threads: [thread(.waiting, id: "c")], waiting: [])
        #expect(hub.state.threads.map(\.id) == ["c", "a", "b"])
        hub.setState(.offline, of: "t3")
        try await until("those of the one that responds stay") { hub.state.threads.map(\.id) == ["c"] }
        #expect(hub.state.source == .online)
        hub.setState(.offline, of: "other")
        // Nobody responds any more: the last state of both counts.
        #expect(hub.state.source == .offline && hub.state.threads.map(\.id) == ["c", "a", "b"])
    }
}
