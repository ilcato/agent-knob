import ClaudeHook
import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOPosix

/// Where the hook takes Claude Code's requests. It is a way to approve commands: the socket is in a folder that only
/// the user can open, and only what was confirmed on the knob is sent from here.
///
/// The dialogue between the two sides is described in `ClaudeHook`.
struct ClaudeHookServer: Sendable {
    enum Event: Sendable {
        case ask(ClaudeRequest, from: Caller)
        /// The hook has finished: Claude Code closed it, or it timed out. With `isDone` it had delivered the decision.
        case ended(Caller, isDone: Bool)
    }

    /// A hook that is waiting.
    struct Caller: Sendable, Hashable {
        private let channel: any Channel

        fileprivate init(_ channel: any Channel) { self.channel = channel }

        /// The request can appear on the knob: the hook waits.
        func hold() { send("wait\n") }

        /// Exits without deciding: the terminal counts.
        func release() {
            send("release\n")
            channel.close(promise: nil)
        }

        /// The hook is still there.
        var isOpen: Bool { channel.isActive }

        /// Gives the decision to Claude Code. `Event.ended` tells whether it arrived. If the hook reads it after that
        /// time it is no longer valid: it may have been stuck, and meanwhile the user was told that the confirmation
        /// is missing.
        func decide(_ decision: ClaudeDecision, within limit: Duration) throws {
            let output = try decision.output()
            let expiry = Date().timeIntervalSince1970 * 1000 + limit / .milliseconds(1)
            var data = ByteBuffer(string: "print \(output.count) \(Int(expiry))\n")
            data.writeBytes(output)
            channel.writeAndFlush(data, promise: nil)
        }

        private func send(_ line: String) { channel.writeAndFlush(ByteBuffer(string: line), promise: nil) }

        static func == (left: Caller, right: Caller) -> Bool { ObjectIdentifier(left.channel) == ObjectIdentifier(right.channel) }
        func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(channel)) }
    }

    /// The text of an edit can be long.
    private static let maximumBytes = 32 << 20

    let events: AsyncStream<Event>
    private let listener: any Channel
    private let callers: NIOLockedValueBox<Set<Caller>>

    static func listen(on socket: String) async throws -> ClaudeHookServer {
        let files = FileManager.default
        let folder = URL(filePath: socket).deletingLastPathComponent().path
        try files.createDirectory(atPath: folder, withIntermediateDirectories: true)
        // Even if the folder was already there: only the user must be able to open it.
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        // Left there from last time. Two bridges with the same configuration cannot be running.
        try? files.removeItem(atPath: socket)

        let (events, continuation) = AsyncStream<Event>.makeStream()
        let callers = NIOLockedValueBox<Set<Caller>>([])
        let listener = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let caller = Caller(channel)
                    callers.withLockedValue { _ = $0.insert(caller) }
                    channel.closeFuture.whenComplete { _ in callers.withLockedValue { _ = $0.remove(caller) } }
                    try channel.pipeline.syncOperations.addHandlers(
                        ByteToMessageHandler(Decoder(), maximumBufferSize: maximumBytes + 64),
                        Handler(caller, events: continuation))
                }
            }
            .bind(unixDomainSocketPath: socket).get()
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: socket)
        return ClaudeHookServer(events: events, listener: listener, callers: callers)
    }

    /// The waiting hooks exit without deciding.
    func close() {
        listener.close(promise: nil)
        for caller in callers.withLockedValue({ $0 }) { caller.release() }
    }

    func isSame(as other: ClaudeHookServer) -> Bool { listener === other.listener }

    private enum Message {
        case ask(ByteBuffer)
        case done
    }

    /// `ask <bytes>` with the data, or `done`.
    private struct Decoder: ByteToMessageDecoder {
        typealias InboundOut = Message
        private var expected: Int?

        mutating func decode(context: ChannelHandlerContext, buffer: inout ByteBuffer) throws -> DecodingState {
            if let count = expected {
                guard let data = buffer.readSlice(length: count) else { return .needMoreData }
                expected = nil
                context.fireChannelRead(wrapInboundOut(.ask(data)))
                return .continue
            }
            guard let end = buffer.readableBytesView.firstIndex(of: UInt8(ascii: "\n")),
                let line = buffer.readString(length: end - buffer.readerIndex)
            else {
                guard buffer.readableBytes < 64 else { throw Malformed() }
                return .needMoreData
            }
            buffer.moveReaderIndex(forwardBy: 1)
            let words = line.split(separator: " ")
            if words == ["done"] {
                context.fireChannelRead(wrapInboundOut(.done))
            } else if words.count == 2, words[0] == "ask", let count = Int(words[1]), 0...maximumBytes ~= count {
                expected = count
            } else {
                throw Malformed()
            }
            return .continue
        }
    }

    private struct Malformed: Error {}

    private final class Handler: ChannelInboundHandler {
        typealias InboundIn = Message
        private let caller: Caller
        private let events: AsyncStream<Event>.Continuation
        private var isDone = false

        init(_ caller: Caller, events: AsyncStream<Event>.Continuation) {
            self.caller = caller
            self.events = events
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            switch unwrapInboundIn(data) {
            case .ask(let data):
                let json = JSONText.repairingSurrogates(Data(data.readableBytesView))
                guard let request = try? JSONDecoder().decode(ClaudeRequest.self, from: json) else { return caller.release() }
                events.yield(.ask(request, from: caller))
            case .done: isDone = true
            }
        }

        func channelInactive(context: ChannelHandlerContext) {
            events.yield(.ended(caller, isDone: isDone))
        }

        func errorCaught(context: ChannelHandlerContext, error: any Error) { context.close(promise: nil) }
    }
}
