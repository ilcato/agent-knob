import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import NIOWebSocket

/// An open WebSocket, on either side. It can be used from any thread: what is sent leaves in the
/// order of the calls.
struct WebSocketConnection: Sendable {
    /// How long to wait for the other side after asking to close.
    private static let closeTimeout = TimeAmount.seconds(5)

    private let frames: NIOAsyncChannel<WebSocketFrame, WebSocketFrame>
    /// The connecting side must mask what it sends (RFC 6455).
    private let isClient: Bool

    private var channel: any Channel { frames.channel }

    var address: String { channel.remoteAddress?.ipAddress ?? "?" }

    /// To be called on the event loop of the channel, once the WebSocket is open.
    init(upgraded channel: any Channel, isClient: Bool, maximumMessageBytes: Int) throws {
        try channel.pipeline.syncOperations.addHandler(
            NIOWebSocketFrameAggregator(
                minNonFinalFragmentSize: 0, maxAccumulatedFrameCount: 4096,
                maxAccumulatedFrameSize: maximumMessageBytes))
        frames = try NIOAsyncChannel(wrappingChannelSynchronously: channel)
        self.isClient = isClient
    }

    func send(_ message: some Encodable) throws {
        send(.text, ByteBuffer(bytes: try JSONText.encode(message)))
    }

    func ping() {
        send(.ping, ByteBuffer())
    }

    func close(code: Int, reason: String = "") {
        var data = ByteBuffer()
        data.write(webSocketErrorCode: WebSocketErrorCode(codeNumber: code))
        data.writeString(reason)
        send(.connectionClose, data)
        let channel = channel
        channel.eventLoop.scheduleTask(in: Self.closeTimeout) { channel.close(promise: nil) }
    }

    /// Closes without saying goodbye: for whoever doesn't respond or no longer has the right to stay
    /// connected.
    func terminate() {
        channel.close(promise: nil)
    }

    /// Delivers the messages until the connection ends, then closes it. Returns the close code sent
    /// by the other side: 1005 if it is missing, 1006 if the connection dropped without a goodbye.
    @BridgeActor
    func receive(
        onMessage: @BridgeActor (Data) throws -> Void, onPong: @BridgeActor () -> Void = {}
    ) async throws -> Int {
        try await frames.executeThenClose { inbound, _ in
            for try await frame in inbound {
                switch frame.opcode {
                case .text, .binary:
                    try onMessage(Data(frame.unmaskedData.readableBytesView))
                case .ping:
                    send(.pong, frame.unmaskedData)
                case .pong:
                    onPong()
                case .connectionClose:
                    var data = frame.unmaskedData
                    let code = data.readInteger(as: UInt16.self)
                    // The confirmation repeats the code. If we were the ones who asked to close it is
                    // one too many, but at that point the other side is no longer listening.
                    send(.connectionClose, code.map { ByteBuffer(integer: $0) } ?? ByteBuffer())
                    return code.map(Int.init) ?? 1005
                default:
                    break
                }
            }
            return 1006
        }
    }

    private func send(_ opcode: WebSocketOpcode, _ data: ByteBuffer) {
        let frame = WebSocketFrame(
            fin: true, opcode: opcode, maskKey: isClient ? .random() : nil, data: data)
        channel.writeAndFlush(frame, promise: nil)
    }
}

// MARK: - The connecting side

extension WebSocketConnection {
    struct OpenError: Error, CustomStringConvertible {
        let description: String
    }

    /// Opens a WebSocket. `tls` applies to `wss`; without it, the server's certificate is what counts.
    static func open(
        _ url: URL, tls: NIOSSLContext? = nil, serverName: String? = nil, timeout: TimeAmount = .seconds(10),
        maximumMessageBytes: Int = 100 << 20
    ) async throws -> WebSocketConnection {
        guard let host = url.host(), let components = URLComponents(url: url, resolvingAgainstBaseURL: true)
        else { throw OpenError(description: "invalid address") }
        let isSecure = url.scheme == "wss"
        let port = url.port ?? (isSecure ? 443 : 80)
        let context = isSecure ? try tls ?? NIOSSLContext(configuration: .makeClientConfiguration()) : nil
        var path = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        if let query = components.percentEncodedQuery { path += "?\(query)" }
        // A numeric address can't act as the server name.
        let isAddress = (try? SocketAddress(ipAddress: host, port: port)) != nil
        return try await open(
            path: path, host: "\(host.contains(":") ? "[\(host)]" : host):\(port)", tls: context,
            serverName: serverName ?? (isAddress ? nil : host), timeout: timeout,
            maximumMessageBytes: maximumMessageBytes
        ) { bootstrap, initializer in
            try await bootstrap.connect(host: host, port: port, channelInitializer: initializer)
        }
    }

    /// Opens a WebSocket on a program's local socket. `LocalSocketError.notRunning` if the program isn't
    /// listening.
    static func open(
        socket: String, timeout: TimeAmount = .seconds(5), maximumMessageBytes: Int = 100 << 20
    ) async throws -> WebSocketConnection {
        let path = try LocalSocket.resolve(socket)
        do {
            return try await open(
                path: "/", host: "localhost", tls: nil, serverName: nil, timeout: timeout,
                maximumMessageBytes: maximumMessageBytes
            ) { bootstrap, initializer in
                try await bootstrap.connect(unixDomainSocketPath: path, channelInitializer: initializer)
            }
        } catch let error as IOError where LocalSocket.isAbsent(error) {
            throw LocalSocketError.notRunning
        }
    }

    private typealias Negotiation = EventLoopFuture<WebSocketConnection>

    private static func open(
        path: String, host: String, tls context: NIOSSLContext?, serverName: String?, timeout: TimeAmount,
        maximumMessageBytes: Int,
        connect: (ClientBootstrap, @escaping @Sendable (any Channel) -> EventLoopFuture<Negotiation>) async throws
            -> Negotiation
    ) async throws -> WebSocketConnection {
        let request = HTTPRequestHead(version: .http1_1, method: .GET, uri: path, headers: ["host": host])
        let bootstrap = ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton).connectTimeout(timeout)
        let negotiation = try await connect(bootstrap) { channel in
            channel.eventLoop.makeCompletedFuture {
                let deadline = channel.eventLoop.scheduleTask(in: timeout) { channel.close(promise: nil) }
                if let context {
                    try channel.pipeline.syncOperations.addHandler(
                        NIOSSLClientHandler(context: context, serverHostname: serverName))
                }
                let upgrader = NIOTypedWebSocketClientUpgrader<WebSocketConnection>(
                    maxFrameSize: maximumMessageBytes,
                    upgradePipelineHandler: { channel, _ in
                        channel.eventLoop.makeCompletedFuture {
                            deadline.cancel()
                            return try WebSocketConnection(
                                upgraded: channel, isClient: true, maximumMessageBytes: maximumMessageBytes)
                        }
                    })
                return try channel.pipeline.syncOperations.configureUpgradableHTTPClientPipeline(
                    configuration: .init(
                        upgradeConfiguration: .init(
                            upgradeRequestHead: request, upgraders: [upgrader],
                            notUpgradingCompletionHandler: { channel in
                                channel.close(promise: nil)
                                return channel.eventLoop.makeFailedFuture(
                                    OpenError(description: "the server didn't open the WebSocket"))
                            })))
            }
        }
        return try await negotiation.get()
    }
}
