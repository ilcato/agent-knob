import NIOConcurrencyHelpers
import NIOCore
import NIOPosix

/// The one in the middle: it forwards everything, records it and can send bytes of its own to the bridge.
final class Wiretap: Sendable {
    private struct Traffic {
        var fromKnob: [[UInt8]] = []
        var fromBridge: [[UInt8]] = []
        var upstream: (any Channel)?
    }

    private let traffic = NIOLockedValueBox(Traffic())
    private let listener: any Channel

    var port: Int { listener.localAddress!.port! }
    var fromKnob: [[UInt8]] { traffic.withLockedValue(\.fromKnob) }
    var fromBridge: [[UInt8]] { traffic.withLockedValue(\.fromBridge) }

    init(target: Int) async throws {
        let traffic = traffic
        listener = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelOption(.autoRead, value: false)
            .childChannelInitializer { downstream in
                ClientBootstrap(group: downstream.eventLoop)
                    .channelInitializer { upstream in
                        upstream.eventLoop.makeCompletedFuture {
                            try upstream.pipeline.syncOperations.addHandler(
                                Relay(to: downstream) { bytes in
                                    traffic.withLockedValue { $0.fromBridge.append(bytes) }
                                })
                        }
                    }
                    .connect(host: "::1", port: target)
                    .flatMap { upstream in
                        traffic.withLockedValue { $0.upstream = upstream }
                        return downstream.eventLoop.makeCompletedFuture {
                            try downstream.pipeline.syncOperations.addHandler(
                                Relay(to: upstream) { bytes in
                                    traffic.withLockedValue { $0.fromKnob.append(bytes) }
                                })
                        }
                    }
                    .flatMap { downstream.setOption(.autoRead, value: true) }
            }
            .bind(host: "::1", port: 0).get()
    }

    func inject(_ bytes: [UInt8]) {
        traffic.withLockedValue(\.upstream)?.writeAndFlush(ByteBuffer(bytes: bytes), promise: nil)
    }

    func close() { listener.close(promise: nil) }

    private final class Relay: ChannelInboundHandler {
        typealias InboundIn = ByteBuffer
        private let other: any Channel
        private let record: ([UInt8]) -> Void

        init(to other: any Channel, record: @escaping ([UInt8]) -> Void) {
            self.other = other
            self.record = record
        }
        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            let buffer = unwrapInboundIn(data)
            record(Array(buffer.readableBytesView))
            other.writeAndFlush(buffer, promise: nil)
        }
        func channelInactive(context: ChannelHandlerContext) { other.close(promise: nil) }
        func errorCaught(context: ChannelHandlerContext, error: any Error) { context.close(promise: nil) }
    }
}

/// Replays recorded bytes in a new connection; returns what the bridge answered.
func replay(_ chunks: [[UInt8]], to port: Int) async throws -> [UInt8] {
    let answers = NIOLockedValueBox<[UInt8]>([])
    final class Reader: ChannelInboundHandler {
        typealias InboundIn = ByteBuffer
        let answers: NIOLockedValueBox<[UInt8]>
        init(_ answers: NIOLockedValueBox<[UInt8]>) { self.answers = answers }
        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            let bytes = Array(unwrapInboundIn(data).readableBytesView)
            answers.withLockedValue { $0 += bytes }
        }
        func errorCaught(context: ChannelHandlerContext, error: any Error) { context.close(promise: nil) }
    }
    let channel = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
        .channelInitializer { channel in
            channel.eventLoop.makeCompletedFuture {
                try channel.pipeline.syncOperations.addHandler(Reader(answers))
            }
        }
        .connect(host: "::1", port: port).get()
    for chunk in chunks {
        channel.writeAndFlush(ByteBuffer(bytes: chunk), promise: nil)
        try await Task.sleep(for: .milliseconds(10))
    }
    try await channel.closeFuture.get()
    return answers.withLockedValue { $0 }
}
