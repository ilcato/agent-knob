import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import NIOWebSocket
import Synchronization

/// Encrypted WebSocket server for the knob: it accepts only local addresses and whoever has the key.
@BridgeActor
final class KnobServer: HubListener {
    struct Timing: Sendable {
        /// Generous: with a weak signal, a lost packet costs seconds.
        var handshake = TimeAmount.seconds(20)
        var hello = TimeAmount.seconds(15)
        var heartbeat = Duration.seconds(15)
        var clock = Duration.seconds(60 * 60)
        /// How long the computer has slept so far.
        var sleptTime: @Sendable () -> Duration = { SleepClock.sleptTime }
    }

    private final class Client {
        let connection: WebSocketConnection
        /// It has sent its greeting: it receives states and alerts.
        var isKnob = false
        /// It has answered the last ping.
        var answered = true
        /// How long the computer had slept the last time the knob was heard from.
        var sleptTime: Duration

        init(_ connection: WebSocketConnection, sleptTime: Duration) {
            self.connection = connection
            self.sleptTime = sleptTime
        }
    }

    /// An open WebSocket and the key it was recognized with.
    private struct Accepted: Sendable {
        let connection: WebSocketConnection
        let key: String
    }

    private typealias Listener = NIOAsyncChannel<EventLoopFuture<Accepted?>, Never>

    /// An answer with all the limits at their maximum reaches about 20 KB.
    private nonisolated static let maximumMessageBytes = 32 * 1024

    let port: Int
    private let hub: Hub
    private let name: String
    private let currentKey: @Sendable () -> String?
    private let timing: Timing
    private let log: Log
    private let key: KeyBox
    private let listener: Listener
    private var clients: [Client] = []
    private let onKnobs: @BridgeActor (Int) -> Void
    private let onCommand: @BridgeActor (KnobCommand, AnswerDesk.Knob) -> Void

    /// The key in use, read by the event loops at every new connection.
    private final class KeyBox: Sendable {
        private let key: Mutex<String>
        init(_ key: String) { self.key = Mutex(key) }
        var value: String {
            get { key.withLock { $0 } }
            set { key.withLock { $0 = newValue } }
        }
    }

    /// Takes the port (0 for any). Connections are accepted with `run()`.
    ///
    /// - Parameters:
    ///   - currentKey: asked for at every round of checks: if it has changed, the knobs that use the old one
    ///     are disconnected.
    ///   - name: the name of the bridge shown in the greeting.
    ///   - onKnobs: how many knobs are connected, at every change.
    ///   - onCommand: receives what the user confirms on the knobs.
    init(
        hub: Hub, key: String, currentKey: @escaping @Sendable () -> String? = { nil }, port: Int,
        name: String, timing: Timing = Timing(), log: @escaping Log = { _ in },
        onKnobs: @escaping @BridgeActor (Int) -> Void = { _ in },
        onCommand: @escaping @BridgeActor (KnobCommand, AnswerDesk.Knob) -> Void
    ) async throws {
        let box = KeyBox(key)
        self.key = box
        self.hub = hub
        self.name = name
        self.currentKey = currentKey
        self.timing = timing
        self.log = log
        self.onKnobs = onKnobs
        self.onCommand = onCommand
        let bind = { (host: String) in
            try await Self.bind(host: host, port: port, key: box, timeout: timing.handshake, log: log)
        }
        do {
            // IPv4 connections arrive on `::` too.
            listener = try await bind("::")
        } catch let error as IOError where error.errnoCode == EADDRINUSE {
            throw error
        } catch {
            // A computer without IPv6: the error differs depending on the system.
            listener = try await bind("0.0.0.0")
        }
        self.port = listener.channel.localAddress?.port ?? port
    }

    private static func bind(
        host: String, port: Int, key: KeyBox, timeout: TimeAmount, log: @escaping Log
    ) async throws -> Listener {
        try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(.tcpOption(.tcp_nodelay), value: 1)
            .bind(host: host, port: port) { channel in
                channel.eventLoop.makeCompletedFuture {
                    try accept(channel, key: key.value, timeout: timeout, log: log)
                }
            }
    }

    /// Prepares a connection that has just arrived. nil if it didn't become a WebSocket.
    private nonisolated static func accept(
        _ channel: any Channel, key: String, timeout: TimeAmount, log: @escaping Log
    ) throws -> EventLoopFuture<Accepted?> {
        let address = channel.remoteAddress?.ipAddress ?? ""
        guard isLocalAddress(address) else {
            channel.close(promise: nil)
            return channel.eventLoop.makeSucceededFuture(nil)
        }
        let deadline = channel.eventLoop.scheduleTask(in: timeout) { channel.close(promise: nil) }
        let pipeline = channel.pipeline.syncOperations
        try pipeline.addHandler(NIOSSLServerHandler(context: KnobTLS.serverContext(key: key)))
        try pipeline.addHandler(
            HandshakeProblems { log("Knob \(address) rejected: \(KnobTLS.problem($0))") })
        let upgrader = NIOTypedWebSocketServerUpgrader<Accepted?>(
            maxFrameSize: maximumMessageBytes,
            shouldUpgrade: { channel, _ in channel.eventLoop.makeSucceededFuture([:]) },
            upgradePipelineHandler: { channel, _ in
                channel.eventLoop.makeCompletedFuture {
                    deadline.cancel()
                    let connection = try WebSocketConnection(
                        upgraded: channel, isClient: false, maximumMessageBytes: maximumMessageBytes)
                    return Accepted(connection: connection, key: key)
                }
            })
        return try pipeline.configureUpgradableHTTPServerPipeline(
            configuration: .init(
                upgradeConfiguration: .init(
                    upgraders: [upgrader],
                    notUpgradingCompletionHandler: { channel in
                        channel.close(promise: nil)
                        return channel.eventLoop.makeSucceededFuture(nil)
                    })))
    }

    /// Accepts the knobs until the task is canceled, then disconnects them and frees the port.
    func run() async throws {
        try await withThrowingDiscardingTaskGroup { group in
            group.addTask { try await self.checkConnections() }
            group.addTask { try await self.repeatClock() }
            try await listener.executeThenClose { negotiations in
                for try await negotiation in negotiations {
                    group.addTask {
                        guard let accepted = try? await negotiation.get() else { return }
                        await self.serve(accepted)
                    }
                }
            }
            group.cancelAll()
        }
    }

    // MARK: A connection

    private func serve(_ accepted: Accepted) async {
        let connection = accepted.connection
        let client = Client(connection, sleptTime: timing.sleptTime())
        let address = connection.address
        // The key may have changed during the handshake.
        if accepted.key == key.value { clients.append(client) } else { connection.terminate() }
        let helloDeadline = Task { [timing] in
            try await Task.sleep(for: .nanoseconds(timing.hello.nanoseconds))
            connection.close(code: KnobProtocol.Close.badHello, reason: "missing greeting")
        }
        var isClosing = false
        do {
            _ = try await connection.receive { data in
                // Disconnected by us: what was already in transit no longer counts.
                guard !isClosing, clients.contains(where: { $0 === client }) else { return }
                let message = try? JSONDecoder().decode(KnobMessage.self, from: data)
                if client.isKnob {
                    // A message left in transit while the computer was asleep may be hours old: a
                    // confirmation is valid only now.
                    let slept = timing.sleptTime()
                    let isStale = slept - client.sleptTime > .seconds(2)
                    client.sleptTime = slept
                    if let message { forward(message, from: connection, isStale: isStale) }
                    return
                }
                helloDeadline.cancel()
                guard let message, message.type == "hello" else {
                    isClosing = true
                    connection.close(code: KnobProtocol.Close.badHello, reason: "invalid greeting")
                    return
                }
                guard message.protocol == KnobProtocol.version else {
                    isClosing = true
                    log("Knob \(address) rejected: protocol \(message.protocol.map(String.init) ?? "?")")
                    connection.close(code: KnobProtocol.Close.badProtocol, reason: "different protocol")
                    return
                }
                log("Knob connected: \(message.device ?? "?") \(message.firmware ?? "?") (\(address))")
                try connection.send(hello())
                try connection.send(hub.state)
                client.isKnob = true
                onKnobs(knobs.count)
                hub.announcePending()
            } onPong: {
                client.answered = true
                client.sleptTime = timing.sleptTime()
            }
        } catch NIOSSLError.uncleanShutdown {
            // It turned off without saying goodbye: it happens.
        } catch is IOError {
            // Network down.
        } catch {
            log("Knob \(address): connection interrupted (\(type(of: error)))")
        }
        helloDeadline.cancel()
        remove(client)
        if client.isKnob { log("Knob disconnected (\(address))") }
    }

    private func forward(_ message: KnobMessage, from connection: WebSocketConnection, isStale: Bool) {
        guard ["respond", "answer", "stop"].contains(message.type) else { return }
        let requestId = message.type == "stop" ? nil : message.requestId ?? ""
        // If the knob has disconnected in the meantime, what is sent gets lost: that is how it should be.
        let knob = AnswerDesk.Knob { isAccepted, code, origin in
            try? connection.send(
                KnobResult(
                    requestId: requestId, responseId: message.responseId, ok: isAccepted, code: code, origin: origin))
        } sendState: { [weak self] in
            if let self { try? connection.send(hub.state) }
        }
        guard let command = message.command else { return knob.send(false, .error, nil) }
        guard !isStale else {
            log("A confirmation from the knob arrived after the computer slept: it was not forwarded")
            return knob.send(false, .offline, nil)
        }
        onCommand(command, knob)
    }

    private var knobs: [Client] { clients.filter(\.isKnob) }

    private func remove(_ client: Client) {
        guard let index = clients.firstIndex(where: { $0 === client }) else { return }
        clients.remove(at: index)
        if client.isKnob { onKnobs(knobs.count) }
    }

    private func disconnect(_ client: Client) {
        // Out of the list right away: closing may take an instant.
        remove(client)
        client.connection.terminate()
    }

    // MARK: Periodic checks

    // The clock stops while the Mac sleeps: on waking, the knob has time to answer.

    private func checkConnections() async throws {
        while true {
            try await Task.sleep(for: timing.heartbeat, clock: .suspending)
            if let latest = currentKey(), latest != key.value {
                key.value = latest
                log("Knob key changed: disconnecting the knobs that use the old one")
                for client in clients { disconnect(client) }
                continue
            }
            // A knob that is off doesn't close the connection: without this check it would stay
            // "connected".
            for client in clients {
                guard client.answered else {
                    disconnect(client)
                    continue
                }
                client.answered = false
                client.connection.ping()
            }
        }
    }

    private func repeatClock() async throws {
        while true {
            try await Task.sleep(for: timing.clock, clock: .suspending)
            _ = broadcast(hello())
        }
    }

    // MARK: To the knobs

    func stateChanged(_ state: KnobState) {
        _ = broadcast(state)
    }

    func alert(_ alert: KnobAlert) -> Bool {
        broadcast(alert)
    }

    private func broadcast(_ message: some Encodable) -> Bool {
        var delivered = false
        for client in knobs where (try? client.connection.send(message)) != nil { delivered = true }
        return delivered
    }

    private func hello() -> BridgeHello { Self.hello(from: name) }

    nonisolated static func hello(
        from name: String, at now: Date = Date(), in zone: TimeZone = .autoupdatingCurrent
    ) -> BridgeHello {
        BridgeHello(
            bridge: name, time: Int(now.timeIntervalSince1970.rounded(.down)),
            utcOffsetMin: zone.secondsFromGMT(for: now) / 60)
    }

    /// true for the addresses of the local network, of Tailscale and of the computer itself.
    nonisolated static func isLocalAddress(_ address: String) -> Bool {
        let plain = address.prefix { $0 != "%" }
        var bytes: [UInt8]
        switch try? SocketAddress(ipAddress: String(plain), port: 0) {
        case .v4(let address): bytes = withUnsafeBytes(of: address.address.sin_addr) { Array($0) }
        case .v6(let address): bytes = withUnsafeBytes(of: address.address.sin6_addr) { Array($0) }
        default: return false
        }
        // An IPv4 address seen from an IPv6 port: `::ffff:192.168.1.7`.
        if bytes.count == 16, bytes.prefix(10).allSatisfy({ $0 == 0 }), bytes[10] == 0xFF, bytes[11] == 0xFF {
            bytes = Array(bytes.suffix(4))
        }
        if bytes.count == 4 {
            return switch (bytes[0], bytes[1]) {
            case (127, _), (10, _), (192, 168), (169, 254), (172, 16...31): true
            // Tailscale.
            case (100, 64...127): true
            default: false
            }
        }
        return bytes == [UInt8](repeating: 0, count: 15) + [1]
            || bytes[0] & 0xFE == 0xFC || (bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80)
    }
}

/// Reports why the encryption didn't start and closes the connection.
private final class HandshakeProblems: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer

    private let report: (any Error) -> Void

    init(report: @escaping (any Error) -> Void) { self.report = report }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        if case .handshakeFailed = error as? NIOSSLError { report(error) }
        context.fireErrorCaught(error)
        context.close(promise: nil)
    }
}
