import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOPosix
import NIOSSL
import Testing

@testable import AgentKnobCore

let testKey = "test-key-made-of-32-characters--"
let otherKey = "another-key-with-32-characters--"

/// A new folder for the configuration: the tests never touch the real one.
func temporaryConfig() -> URL {
    URL.temporaryDirectory.appending(path: "agent-knob-\(UUID().uuidString)/bridge.json")
}

@BridgeActor
func until(
    _ what: Comment, within limit: Duration = .seconds(8), sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: @BridgeActor () throws -> Bool
) async throws {
    let deadline = ContinuousClock.now + limit
    while try !condition() {
        try #require(.now < deadline, "timed out waiting: \(what)", sourceLocation: sourceLocation)
        try await Task.sleep(for: .milliseconds(5))
    }
}

/// The contents of a JSON message, to be compared regardless of the order of the fields.
func object(_ json: String) -> NSDictionary {
    (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? NSDictionary ?? [:]
}

func json(_ message: some Encodable) throws -> String {
    String(decoding: try JSONText.encode(message), as: UTF8.self)
}

extension KnobTLS {
    /// The same choices as the knob.
    static func clientContext(key: String) throws -> NIOSSLContext {
        var tls = configuration
        tls.pskClientProvider = { _ in
            PSKClientIdentityResponse(key: NIOSSLSecureBytes(key.utf8), identity: identity)
        }
        return try NIOSSLContext(configuration: tls)
    }
}

/// A fake knob: it says hello and keeps what it receives.
@BridgeActor
final class TestKnob {
    static let hello = #"{"type":"hello","protocol":2,"device":"test","firmware":"0"}"#

    private(set) var messages: [String] = []
    /// The code with which the bridge closed the connection.
    private(set) var closeCode: Int?
    private let connection: WebSocketConnection

    /// On `::1` only the bridge responds: on `127.0.0.1` macOS can give the same port number to a
    /// server of another test.
    init(
        port: Int, host: String = "[::1]", key: String = testKey, hello: String = TestKnob.hello
    ) async throws {
        connection = try await WebSocketConnection.open(
            URL(string: "wss://\(host):\(port)")!, tls: KnobTLS.clientContext(key: key),
            serverName: KnobTLS.identity)
        Task {
            let code = try? await connection.receive { messages.append(String(decoding: $0, as: UTF8.self)) }
            closeCode = code ?? 1006
        }
        try send(hello)
    }

    var types: [String] { messages.compactMap { object($0)["type"] as? String } }

    func send(_ json: String) throws { try connection.send(RawJSON(json)) }
    func disconnect() { connection.terminate() }

    private struct RawJSON: Encodable {
        let value: JSONValue
        init(_ json: String) throws { value = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)) }
        func encode(to encoder: any Encoder) throws { try value.encode(to: encoder) }
    }
}

/// Runs the knob's server for the duration of the test.
@BridgeActor
func withServer(
    _ hub: Hub, key: String = testKey, currentKey: @escaping @Sendable () -> String? = { nil },
    name: String = "mac", timing: KnobServer.Timing = .init(), log: @escaping Log = { _ in },
    onCommand: @escaping @BridgeActor (KnobCommand, AnswerDesk.Knob) -> Void = { $1.send(false, .readOnly, nil) },
    _ body: @BridgeActor (KnobServer) async throws -> Void
) async throws {
    let server = try await KnobServer(
        hub: hub, key: key, currentKey: currentKey, port: 0, name: name, timing: timing, log: log,
        onCommand: onCommand)
    hub.listen(server)
    let running = Task { try await server.run() }
    defer { running.cancel() }
    try await body(server)
}

func thread(_ status: ThreadStatus, id: String = "t1", title: String = "t", unread: Bool? = nil) -> ThreadSummary {
    ThreadSummary(id: id, project: "p", title: title, provider: "claude", status: status, unread: unread)
}

/// T3, and two made-up programs that connect without a code and cannot be answered.
extension SourceTraits {
    static let t3 = SourceTraits(
        id: "t3", name: "T3 Code", shortName: "T3", connection: .code, isControllable: true)
    static let other = SourceTraits(id: "other", name: "Other", connection: .localSocket)
    static let third = SourceTraits(id: "third", name: "Third", connection: .localSocket)
}

/// A program that cannot be answered. The test gives it its agents.
final class FakeSource: ConnectableSource {
    nonisolated let traits = SourceTraits.other
    private(set) var reporter: SourceReporter?

    nonisolated init() {}

    func connect(with code: String?) {}
    func disconnect() {}

    func run(reportingTo reporter: SourceReporter) async {
        self.reporter = reporter
        await Phases.rest()
    }
}

/// Collects the log or the states, from any thread.
final class Collector<Element: Sendable>: Sendable {
    private let box = NIOLockedValueBox<[Element]>([])
    var all: [Element] { box.withLockedValue { $0 } }
    func add(_ element: Element) { box.withLockedValue { $0.append(element) } }
}
