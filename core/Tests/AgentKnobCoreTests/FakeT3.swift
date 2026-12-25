import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOWebSocket

@testable import AgentKnobCore

/// A fake server with the same protocol as T3 Code.
final class FakeT3: Sendable {
    /// - Parameters:
    ///   - run: the current run; empty if it has finished, nil if T3 doesn't say.
    ///   - isStopping: it has already been asked to stop.
    ///   - queued: a message written later, in the queue: for T3 this is the latest run.
    static func thread(
        isPending: Bool, title: String = "Login", run: String? = nil, isStopping: Bool = false,
        queued: String? = nil
    ) -> String {
        let request = #"{"id":"r1","kind":"command","createdAt":"2026-12-24T17:42:00Z"}"#
        let runs =
            switch run {
            case nil: ""
            case "": #""activeRunId":null,"latestRunId":"finished","latestRunStopRequested":\#(isStopping),"#
            case let run?: #""activeRunId":"\#(run)","latestRunId":"\#(queued ?? run)","latestRunStopRequested":\#(isStopping && queued == nil),"#
            }
        return """
            {"id":"t1","projectId":"p1","title":"\(title)","providerInstanceId":"claudeAgent",\(runs)
            "status":"\(run == "" ? "interrupted" : "running")","pendingRuntimeRequest":\(isPending ? request : "null"),
            "lineage":{"parentThreadId":null,"relationshipToParent":null},"settledOverride":null,
            "updatedAt":"2026-12-24T17:42:00Z","archivedAt":null,"deletedAt":null}
            """
    }

    /// What T3 does when it receives an answer.
    enum Behavior: Sendable {
        /// It carries it out. With `updateFirst` whoever follows the list knows before whoever answered.
        case accept(updateFirst: Bool)
        case refuse
        /// It records it, but responds with an error. Whoever follows the list knows shortly after.
        case acceptButFail
        /// The request was resolved by someone else an instant before, or the run finished by itself.
        case resolvedElsewhere
        /// The connection drops halfway: the answer arrived, the outcome didn't.
        case drop
        case ignore
        case unauthorized
    }

    private struct State {
        var requests: [String] = []
        var acks = 0
        var subscription = ""
        var subscriptionOptions: String?
        var socket: (any Channel)?
        /// The accepted connections, to be closed at the end.
        var channels: [any Channel] = []
        var isRevoked = false
        /// T3 no longer allows reading, even though the token said so.
        var isReadingDenied = false
        /// It denies it as soon as the bridge connects.
        var isTicketDenied = false
        /// The permissions T3 gives at the next renewal.
        var renewedScopes = "orchestration:read orchestration:operate"
        var behavior = Behavior.accept(updateFirst: false)
        var commands: [String] = []
        /// The latest command that hasn't been answered yet.
        var unanswered: String?
        var request = FakeT3.approval()
        var isPending = false
        /// The current run: see `thread(isPending:title:run:isStopping:)`.
        var run: String?
        var isStopping = false
        var queued: String?

        var thread: String {
            FakeT3.thread(isPending: isPending, run: run, isStopping: isStopping, queued: queued)
        }
        /// How long T3 takes to give the details of a request.
        var detailsDelay = TimeAmount.zero
        /// How long it takes to issue or renew a token.
        var tokenDelay = TimeAmount.zero
        var tokens = 0
    }

    /// A request as `getThreadProjection` gives it.
    static func approval(
        kind: String = "command", prompt: String = "pnpm test", options: String? = nil, capability: String = "live"
    ) -> (runtime: String, item: String) {
        let options = options.map { #","options":\#($0)"# } ?? ""
        return (
            #"{"id":"r1","kind":"\#(kind)","status":"STATUS","responseCapability":{"type":"\#(capability)","providerSessionId":"s"},"createdAt":"2026-12-24T17:42:00Z"}"#,
            #"{"type":"approval_request","requestId":"r1","prompt":"\#(prompt)"\#(options)}"#
        )
    }

    static func question(_ questions: String, capability: String = "live") -> (runtime: String, item: String) {
        (
            #"{"id":"r1","kind":"user_input","status":"STATUS","responseCapability":{"type":"\#(capability)"},"createdAt":"2026-12-24T17:42:00Z"}"#,
            #"{"type":"user_input_request","requestId":"r1","questions":\#(questions)}"#
        )
    }

    private let state = NIOLockedValueBox(State())
    private let listener: any Channel

    var url: String { "http://127.0.0.1:\(port)" }
    var port: Int { listener.localAddress!.port! }
    var requests: [String] { state.withLockedValue(\.requests) }
    var acks: Int { state.withLockedValue(\.acks) }
    var subscriptionOptions: String? { state.withLockedValue(\.subscriptionOptions) }
    /// The commands received, from the first.
    var commands: [String] { state.withLockedValue(\.commands) }

    func delayTokens(by delay: TimeAmount) { state.withLockedValue { $0.tokenDelay = delay } }

    /// The bridge is connected.
    var isOpen: Bool { state.withLockedValue(\.socket)?.isActive == true }

    /// From now on every read is refused because the permission is missing.
    func denyReading() { state.withLockedValue { $0.isReadingDenied = true } }

    /// The connection drops, and at the next one T3 says that a permission is missing.
    func denyTicket() {
        state.withLockedValue { $0.isTicketDenied = true }
        drop()
    }

    func renew(with scopes: String) { state.withLockedValue { $0.renewedScopes = scopes } }

    func delayDetails(by delay: TimeAmount) { state.withLockedValue { $0.detailsDelay = delay } }

    func behave(_ behavior: Behavior) { state.withLockedValue { $0.behavior = behavior } }

    /// An agent asks for something. Without `announcing` T3 knows, but whoever follows the list doesn't yet.
    func ask(_ request: (runtime: String, item: String), announcing: Bool = true) {
        state.withLockedValue {
            $0.request = request
            $0.isPending = true
        }
        if announcing { announce() }
    }

    /// The request was resolved on the computer.
    func resolve(announcing: Bool = true) {
        state.withLockedValue { $0.isPending = false }
        if announcing { announce() }
    }

    /// An agent starts working, or finishes if `run` is empty.
    func work(on run: String, isStopping: Bool = false, queued: String? = nil, announcing: Bool = true) {
        state.withLockedValue {
            $0.run = run
            $0.isStopping = isStopping
            $0.queued = queued
        }
        if announcing { announce() }
    }

    func announce() {
        let thread = state.withLockedValue(\.thread)
        push(#"{"kind":"thread.updated","sequence":9,"location":"active","thread":\#(thread)}"#)
    }

    /// Responds now to the ignored command.
    func acceptLate() {
        let (socket, id) = state.withLockedValue { ($0.socket, $0.unanswered) }
        guard let socket, let id else { return }
        Socket.send(#"{"_tag":"Exit","requestId":"\#(id)","exit":{"_tag":"Success","value":{"sequence":7}}}"#, on: socket)
    }

    /// The user removes the bridge from the authorized clients: T3 closes the connection.
    func revoke() {
        state.withLockedValue { $0.isRevoked = true }
        drop()
    }

    init(protocolVersion: Int = 2) async throws {
        let state = state
        listener = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    state.withLockedValue { $0.channels.append(channel) }
                    let upgrader = NIOWebSocketServerUpgrader(
                        maxFrameSize: 1 << 20,
                        shouldUpgrade: { channel, head in
                            let query = URLComponents(string: head.uri)
                            let fields = Dictionary(
                                (query?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
                            let isValid =
                                query?.path == "/ws"
                                && fields["wsTicket"] == "tic+ket/=="
                                && fields["orchestrationProtocol"] == "2" && fields["dpop"]?.isEmpty == false
                            return channel.eventLoop.makeSucceededFuture(isValid ? [:] : nil)
                        },
                        upgradePipelineHandler: { channel, _ in
                            channel.eventLoop.makeCompletedFuture {
                                state.withLockedValue { $0.socket = channel }
                                try channel.pipeline.syncOperations.addHandler(Socket(state))
                            }
                        })
                    let pipeline = channel.pipeline.syncOperations
                    let web = Web(state, protocolVersion: protocolVersion)
                    try pipeline.configureHTTPServerPipeline(
                        withServerUpgrade: (
                            upgraders: [upgrader],
                            completionHandler: { $0.pipeline.syncOperations.removeHandler(name: "web", promise: nil) }
                        ))
                    try pipeline.addHandler(web, name: "web")
                }
            }
            .bind(host: "127.0.0.1", port: 0).get()
    }

    /// Sends an update to whoever follows the list.
    func push(_ value: String) {
        let (socket, subscription) = state.withLockedValue { ($0.socket, $0.subscription) }
        guard let socket else { return }
        Socket.send(#"{"_tag":"Chunk","requestId":"\#(subscription)","values":[\#(value)]}"#, on: socket)
    }

    /// Drops the connection without saying goodbye.
    func drop() { state.withLockedValue(\.socket)?.close(promise: nil) }

    func close() {
        listener.close(promise: nil)
        for channel in state.withLockedValue(\.channels) { channel.close(promise: nil) }
    }

    private final class Socket: ChannelInboundHandler {
        typealias InboundIn = WebSocketFrame
        private let state: NIOLockedValueBox<State>
        init(_ state: NIOLockedValueBox<State>) { self.state = state }

        static func send(_ text: String, on channel: any Channel) {
            channel.writeAndFlush(
                WebSocketFrame(fin: true, opcode: .text, data: ByteBuffer(string: text)), promise: nil)
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            let frame = unwrapInboundIn(data)
            guard frame.opcode == .text else { return }
            let message = object(String(buffer: frame.unmaskedData))
            let id = message["id"] as? String ?? ""
            if message["_tag"] as? String == "Ack" { state.withLockedValue { $0.acks += 1 } }
            let isCommand = message["tag"] as? String == "orchestration.dispatchCommand"
            if message["tag"] != nil, !isCommand, state.withLockedValue(\.isReadingDenied) {
                return refuse(id, "EnvironmentAuthorizationError", context)
            }
            switch message["tag"] as? String {
            case "orchestration.dispatchCommand":
                dispatch(id, message["payload"] as? NSDictionary ?? [:], context)
            case "orchestration.subscribeShell":
                let payload = (message["payload"] as? [String: Bool] ?? [:]).description
                state.withLockedValue {
                    $0.subscription = id
                    $0.subscriptionOptions = payload
                }
                let thread = state.withLockedValue(\.thread)
                Self.send(
                    #"{"_tag":"Chunk","requestId":"\#(id)","values":[{"kind":"snapshot","snapshot":{"projects":[{"id":"p1","title":"shop"}],"threads":[\#(thread)]}}]}"#,
                    on: context.channel)
            case "orchestration.getThreadProjection":
                let (request, isPending) = state.withLockedValue { ($0.request, $0.isPending) }
                let runtime = request.runtime.replacing("STATUS", with: isPending ? "pending" : "resolved")
                let fields = (message["payload"] as? NSDictionary)?["fields"] as? [String] ?? []
                let run = state.withLockedValue(\.run) ?? ""
                let status = run.isEmpty ? "completed" : "running"
                let stop =
                    state.withLockedValue(\.isStopping)
                    ? #",{"type":"run_interrupt_request","runId":"\#(run)","status":"completed"}"# : ""
                let items =
                    fields.contains("turnItems")
                    ? #","turnItems":[{"type":"run_interrupt_request","runId":"\#(run)","status":"cancelled"},{"type":"reasoning"}\#(stop)]"# : ""
                let value =
                    fields.contains("runs")
                    // The order doesn't matter: the number does.
                    ? #"{"runs":[{"id":"\#(run)","ordinal":2,"status":"\#(status)"},{"id":"old","ordinal":1,"status":"completed"},{"id":"queued-run","ordinal":3,"status":"queued"}]\#(items)}"#
                    : #"{"runtimeRequests":[\#(runtime)],"turnItems":[{"type":"assistant_message","prompt":7},\#(request.item)]}"#
                let channel = context.channel
                context.eventLoop.scheduleTask(in: state.withLockedValue(\.detailsDelay)) {
                    Self.send(
                        #"[{"_tag":"Pong"},{"_tag":"Exit","requestId":"\#(id)","exit":{"_tag":"Success","value":\#(value)}}]"#,
                        on: channel)
                }
            default:
                break
            }
        }

        private func dispatch(_ id: String, _ command: NSDictionary, _ context: ChannelHandlerContext) {
            let json = (try? JSONSerialization.data(withJSONObject: command)) ?? Data()
            let behavior = state.withLockedValue {
                $0.commands.append(String(decoding: json, as: UTF8.self))
                return $0.behavior
            }
            let isStop = command["type"] as? String == "run.interrupt"
            let isPossible = state.withLockedValue { state in
                isStop ? state.run?.isEmpty == false && state.run == command["runId"] as? String : state.isPending
            }
            let success = #"{"_tag":"Exit","requestId":"\#(id)","exit":{"_tag":"Success","value":{"sequence":7}}}"#
            switch behavior {
            case .accept where !isPossible: refuse(id, "OrchestrationV2DispatchCommandError", context)
            case .accept(let updateFirst):
                state.withLockedValue { if isStop { $0.isStopping = true } else { $0.isPending = false } }
                if updateFirst {
                    announce()
                    let channel = context.channel
                    // Longer than the bridge waits before publishing a change.
                    context.eventLoop.scheduleTask(in: .milliseconds(400)) { Self.send(success, on: channel) }
                } else {
                    Self.send(success, on: context.channel)
                    announce()
                }
            case .refuse:
                refuse(id, "OrchestrationV2DispatchCommandError", context)
            case .acceptButFail:
                state.withLockedValue { if isStop { $0.isStopping = true } else { $0.isPending = false } }
                refuse(id, "OrchestrationV2DispatchCommandError", context)
                context.eventLoop.assumeIsolated().scheduleTask(in: .milliseconds(60)) { self.announce() }
            case .resolvedElsewhere:
                state.withLockedValue { if isStop { $0.run = "" } else { $0.isPending = false } }
                refuse(id, "OrchestrationV2DispatchCommandError", context)
            case .drop:
                context.close(promise: nil)
            case .ignore:
                state.withLockedValue { $0.unanswered = id }
            case .unauthorized:
                refuse(id, "EnvironmentAuthorizationError", context)
            }
        }

        private func announce() {
            let (socket, subscription, thread) = state.withLockedValue { ($0.socket, $0.subscription, $0.thread) }
            guard let socket else { return }
            Self.send(
                #"{"_tag":"Chunk","requestId":"\#(subscription)","values":[{"kind":"thread.updated","location":"active","thread":\#(thread)}]}"#,
                on: socket)
        }

        private func refuse(_ id: String, _ tag: String, _ context: ChannelHandlerContext) {
            Self.send(
                #"{"_tag":"Exit","requestId":"\#(id)","exit":{"_tag":"Failure","cause":[{"_tag":"Fail","error":{"_tag":"\#(tag)","message":"secret-text"}}]}}"#,
                on: context.channel)
        }

        func errorCaught(context: ChannelHandlerContext, error: any Error) { context.close(promise: nil) }
    }

    private final class Web: ChannelInboundHandler, RemovableChannelHandler {
        typealias InboundIn = HTTPServerRequestPart
        typealias OutboundOut = HTTPServerResponsePart
        private let state: NIOLockedValueBox<State>
        private let protocolVersion: Int
        private var head: HTTPRequestHead?
        private var body = ""
        init(_ state: NIOLockedValueBox<State>, protocolVersion: Int) {
            self.state = state
            self.protocolVersion = protocolVersion
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            switch unwrapInboundIn(data) {
            case .head(let head):
                self.head = head
                body = ""
            case .body(let part):
                body += String(buffer: part)
            case .end:
                guard let head else { return }
                state.withLockedValue { $0.requests.append("\(head.method) \(head.uri) \(body)") }
                let (status, reply) = answer(head)
                let headers: HTTPHeaders = [
                    "content-type": "application/json", "content-length": "\(reply.utf8.count)",
                ]
                let channel = context.channel
                let delay = head.uri == "/oauth/token" ? state.withLockedValue(\.tokenDelay) : .zero
                context.eventLoop.scheduleTask(in: delay) {
                    let response = HTTPResponseHead(version: .http1_1, status: status, headers: headers)
                    channel.write(HTTPServerResponsePart.head(response), promise: nil)
                    channel.write(HTTPServerResponsePart.body(.byteBuffer(ByteBuffer(string: reply))), promise: nil)
                    channel.writeAndFlush(HTTPServerResponsePart.end(nil), promise: nil)
                }
            }
        }
        func errorCaught(context: ChannelHandlerContext, error: any Error) { context.close(promise: nil) }

        private func answer(_ head: HTTPRequestHead) -> (HTTPResponseStatus, String) {
            let hasProof = head.headers["dpop"].first?.split(separator: ".").count == 3
            switch head.uri {
            case "/.well-known/t3/environment":
                return (
                    .ok,
                    #"{"environmentId":"env","label":"fake","serverVersion":"0.1.17","orchestrationProtocolVersion":\#(protocolVersion),"capabilities":{"shellOlderSettled":true}}"#
                )
            case "/oauth/token" where hasProof:
                if body.contains("subject_token=WRONG&") {
                    return (.unauthorized, #"{"code":"auth_invalid","reason":"invalid_credential"}"#)
                }
                // Like T3: it grants what is asked, if the code allows it.
                let isRenewal = body.contains("subject_token=token-")
                let offered: Set =
                    if body.contains("subject_token=READ-ONLY&") {
                        ["orchestration:read"]
                    } else if body.contains("subject_token=ANSWERS-ONLY&") {
                        ["orchestration:operate"]
                    } else if body.contains("subject_token=OTHER&") {
                        ["terminal:operate"]
                    } else {
                        ["orchestration:read", "orchestration:operate", "terminal:operate"]
                    }
                let asked = body.split(separator: "&").first { $0.hasPrefix("scope=") }?.dropFirst(6)
                    .replacing("%3A", with: ":").split(separator: "%20").map(String.init) ?? []
                let granted = asked.filter(offered.contains).joined(separator: " ")
                if !isRenewal, granted.isEmpty {
                    return (.badRequest, #"{"code":"invalid_request","reason":"scope_not_granted"}"#)
                }
                let (number, renewed) = state.withLockedValue { state in
                    state.tokens += 1
                    return (state.tokens, state.renewedScopes)
                }
                return (
                    .ok,
                    #"{"access_token":"token-\#(number)","expires_in":3600,"scope":"\#(isRenewal ? renewed : granted)"}"#
                )
            case "/api/auth/websocket-ticket/rpc"
            where hasProof && head.headers["authorization"].first?.hasPrefix("DPoP token") == true:
                if state.withLockedValue(\.isRevoked) {
                    return (.unauthorized, #"{"code":"auth_invalid","reason":"invalid_credential"}"#)
                }
                if state.withLockedValue(\.isTicketDenied) {
                    return (.forbidden, #"{"code":"insufficient_scope","requiredScope":"orchestration:read"}"#)
                }
                return (.ok, #"{"ticket":"tic+ket/==","expiresAt":"2026-12-24T17:42:00Z"}"#)
            default:
                return (.notFound, "{}")
            }
        }
    }
}
