import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOWebSocket

@testable import AgentKnobCore

/// Codex's shared service, fake: the same messages, in the same order, as the real one (0.180.0, observed with a
/// fake model). An imaginary terminal is always connected: `answer` plays its part.
final class FakeCodex: Sendable {
    /// What it does when it receives an answer, or a stop.
    enum Behavior: Sendable {
        case accept
        /// An instant earlier the terminal answered, with that decision. The bridge's answer does not count.
        case answeredFirst(String)
        /// The request closes, but the command works for a long time without writing anything.
        case workSilently
        /// The connection goes down halfway.
        case drop
        case ignore
        /// The run finishes by itself while the stop is on its way.
        case finishFirst
    }

    struct Ask: Sendable {
        var id: Int
        var method: String
        /// The rest of the parameters, without the session and the run.
        var fields: String
        var itemId: String
        /// The file changes, which arrive before the request.
        var changes: String?
    }

    struct Session: Sendable {
        var id: String
        var preview = "Fix the prices"
        var name: String?
        var cwd = "/work/shop"
        var parent: String?
        /// The run in progress, or the last one.
        var turn: String?
        var turnStatus = "completed"
        var error: String?
        var isUnread = false
        var asks: [Ask] = []
        var updatedAt = 1_798_207_266

        var isActive: Bool { turn != nil && turnStatus == "inProgress" }
        var status: String {
            guard isActive else { return #"{"type":"idle"}"# }
            let flags = Set(asks.map { $0.method.hasSuffix("requestUserInput") ? #""waitingOnUserInput""# : #""waitingOnApproval""# })
            return #"{"type":"active","activeFlags":[\#(flags.sorted().joined(separator: ","))]}"#
        }
        var json: String {
            func text(_ value: String?) -> String { value.map { "\"\($0)\"" } ?? "null" }
            return """
                {"id":"\(id)","preview":"\(preview)","name":\(text(name)),"cwd":"\(cwd)","parentThreadId":\(text(parent)),
                "updatedAt":\(updatedAt),"status":\(status),"ephemeral":false,"source":"vscode","turns":[]}
                """
        }
        var turnJson: String {
            let failure = error.map { #"{"message":"\#($0)","codexErrorInfo":null}"# } ?? "null"
            return """
                {"id":"\(turn ?? "")","status":"\(turnStatus)","error":\(failure),"startedAt":1798207266,
                "completedAt":\(turnStatus == "inProgress" ? "null" : "1798207286"),"durationMs":20000,"itemsView":"summary",
                "items":[{"type":"userMessage","id":"u","content":[]},{"type":"agentMessage","id":"m","text":"Done, I fixed the prices."}]}
                """
        }
    }

    private struct State {
        var sessions: [String: Session] = [:]
        var channel: (any Channel)?
        var channels: [any Channel] = []
        var followers: Set<String> = []
        var received: [String] = []
        var problems: [String] = []
        var behavior = Behavior.accept
        /// How long it takes to respond to a read.
        var delay = TimeAmount.zero
        var isOutdated = false
    }

    /// Everything the bridge can ask, with the only parameters allowed.
    private static let allowed: [String: Set<String>] = [
        "initialize": ["clientInfo", "capabilities"], "thread/loaded/list": [], "thread/read": ["threadId"],
        "thread/turns/list": ["threadId", "limit", "sortDirection", "itemsView"],
        "thread/resume": ["threadId", "excludeTurns"], "thread/unsubscribe": ["threadId"],
        "turn/interrupt": ["threadId", "turnId"],
    ]

    private let state = NIOLockedValueBox(State())
    private let listener = NIOLockedValueBox<(any Channel)?>(nil)
    let socket: String

    /// The answers and the stops received.
    var commands: [String] {
        state.withLockedValue(\.received).filter { !$0.contains(#""method""#) || $0.contains("turn/interrupt") }
    }
    var received: [String] { state.withLockedValue(\.received) }
    /// What the bridge must not send.
    var problems: [String] { state.withLockedValue(\.problems) }
    /// The sessions that the bridge is following, and which therefore stay loaded.
    var followed: Set<String> { state.withLockedValue(\.followers) }

    init(listening: Bool = true) async throws {
        socket = URL.temporaryDirectory.appending(path: "ak-\(UUID().uuidString.prefix(8)).sock").path
        if listening { try await start() }
    }

    func start() async throws {
        try? FileManager.default.removeItem(atPath: socket)
        let state = state
        let channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    state.withLockedValue { $0.channels.append(channel) }
                    let upgrader = NIOWebSocketServerUpgrader(
                        maxFrameSize: 1 << 20, shouldUpgrade: { channel, _ in channel.eventLoop.makeSucceededFuture([:]) },
                        upgradePipelineHandler: { channel, _ in
                            channel.eventLoop.makeCompletedFuture {
                                state.withLockedValue { $0.channel = channel }
                                try channel.pipeline.syncOperations.addHandler(Handler(self))
                            }
                        })
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline(
                        withServerUpgrade: (upgraders: [upgrader], completionHandler: { _ in }))
                }
            }
            .bind(unixDomainSocketPath: socket).get()
        listener.withLockedValue { $0 = channel }
    }

    /// The service closes: the requests in progress are no longer there.
    func close() {
        listener.withLockedValue { $0 }?.close(promise: nil)
        try? FileManager.default.removeItem(atPath: socket)
        state.withLockedValue {
            for channel in $0.channels { channel.close(promise: nil) }
            $0.channels = []
            $0.channel = nil
            $0.followers = []
        }
    }

    /// Only the bridge's connection goes down.
    func drop() {
        state.withLockedValue {
            $0.followers = []
            return $0.channel
        }?.close(promise: nil)
    }

    func behave(_ behavior: Behavior) { state.withLockedValue { $0.behavior = behavior } }
    func delay(by delay: TimeAmount) { state.withLockedValue { $0.delay = delay } }
    /// A version that does not know the bridge's requests.
    func becomeOutdated() { state.withLockedValue { $0.isOutdated = true } }

    // MARK: What happens in the terminals

    /// Changes a session, or creates it. Without `announcing` the service knows and the bridge does not yet.
    func change(_ id: String, announcing: Bool = true, _ body: (inout Session) -> Void) {
        let (isNew, before, session) = state.withLockedValue { state in
            let before = state.sessions[id]
            var session = before ?? Session(id: id)
            body(&session)
            state.sessions[id] = session
            return (before == nil, before?.status, session)
        }
        guard announcing else { return }
        if isNew { push("thread/started", #"{"thread":\#(session.json)}"#) }
        if before != session.status || isNew { pushStatus(session) }
    }

    /// A session that is working.
    func work(_ id: String, turn: String = "turn-1", announcing: Bool = true) {
        change(id, announcing: announcing) {
            $0.turn = turn
            $0.turnStatus = "inProgress"
        }
    }

    /// The run finishes.
    func finish(_ id: String, _ status: String = "completed", unread: Bool = true, error: String? = nil) {
        change(id) {
            $0.turnStatus = status
            $0.isUnread = unread
            $0.error = error
            $0.asks = []
        }
        if unread { push("thread/readState/changed", #"{"threadId":"\#(id)","readState":{"firstUnread":{"type":"turn"},"revision":"r"}}"#) }
        push("turn/completed", #"{"threadId":"\#(id)","turn":{"id":"t","status":"\#(status)"}}"#)
    }

    /// The terminal closes, and the service unloads the session.
    func unload(_ id: String) {
        state.withLockedValue { $0.sessions[id] = nil }
        push("thread/status/changed", #"{"threadId":"\#(id)","status":{"type":"notLoaded"}}"#)
        push("thread/closed", #"{"threadId":"\#(id)"}"#)
    }

    /// An agent asks something, in the terminal and to whoever follows the session.
    func ask(_ id: String, _ ask: Ask, announcing: Bool = true) {
        change(id, announcing: false) {
            $0.turn = $0.turn ?? "turn-1"
            $0.turnStatus = "inProgress"
        }
        change(id, announcing: announcing) { $0.asks.append(ask) }
        if followed.contains(id) { send(ask, in: id) }
    }

    /// The terminal answers. The bridge knows only if it is following the session.
    func answer(_ askId: Int, in id: String, _ decision: String, announcing: Bool = true) {
        settle(askId, in: id, isRefusal: ["decline", "cancel"].contains(decision), announcing: announcing)
    }

    private func settle(_ askId: Int, in id: String, isRefusal: Bool, silently: Bool = false, announcing: Bool = true) {
        let ask = state.withLockedValue { $0.sessions[id]?.asks.first { $0.id == askId } }
        change(id, announcing: false) { $0.asks.removeAll { $0.id == askId } }
        guard announcing, let ask, let session = state.withLockedValue({ $0.sessions[id] }) else { return }
        if followed.contains(id) { push("serverRequest/resolved", #"{"threadId":"\#(id)","requestId":\#(askId)}"#) }
        pushStatus(session)
        guard !silently, followed.contains(id), !ask.method.hasSuffix("requestUserInput") else { return }
        let type = ask.changes == nil ? "commandExecution" : "fileChange"
        push(
            "item/completed",
            #"{"threadId":"\#(id)","turnId":"t","item":{"type":"\#(type)","id":"\#(ask.itemId)","status":"\#(isRefusal ? "declined" : "completed")"}}"#)
    }

    // MARK: Messages

    private func pushStatus(_ session: Session) {
        push("thread/status/changed", #"{"threadId":"\#(session.id)","status":\#(session.status)}"#)
    }

    func push(_ method: String, _ params: String) { send(#"{"method":"\#(method)","params":\#(params)}"#) }

    private func send(_ ask: Ask, in id: String) {
        if let changes = ask.changes {
            push("item/started", #"{"threadId":"\#(id)","turnId":"t","item":{"type":"fileChange","id":"\#(ask.itemId)","status":"inProgress","changes":\#(changes)}}"#)
        }
        send(
            #"{"method":"\#(ask.method)","id":\#(ask.id),"params":{"threadId":"\#(id)","turnId":"t","itemId":"\#(ask.itemId)","startedAtMs":\#(1_798_207_300_000 + ask.id),\#(ask.fields)}}"#)
    }

    private func send(_ text: String) {
        guard let channel = state.withLockedValue(\.channel) else { return }
        channel.writeAndFlush(WebSocketFrame(fin: true, opcode: .text, data: ByteBuffer(string: text)), promise: nil)
    }

    private func reply(_ id: Any, _ result: String, late: Bool = false) {
        let delay = late ? state.withLockedValue(\.delay) : .zero
        MultiThreadedEventLoopGroup.singleton.any().scheduleTask(in: delay) { [text = #"{"id":\#(id),"result":\#(result)}"#] in
            self.send(text)
        }
    }

    private func refuse(_ id: Any, _ message: String) {
        send(#"{"id":\#(id),"error":{"code":-32600,"message":"\#(message)"}}"#)
    }

    fileprivate func receive(_ text: String) {
        let message = object(text)
        state.withLockedValue { $0.received.append(text) }
        guard let method = message["method"] as? String else { return receiveAnswer(message, text) }
        if method == "initialized", message["id"] == nil { return }
        let params = message["params"] as? [String: Any] ?? [:]
        guard let allowed = Self.allowed[method], Set(params.keys) == allowed, let id = message["id"] else {
            return state.withLockedValue { $0.problems.append(text) }
        }
        if state.withLockedValue(\.isOutdated) { return refuse(id, "Invalid request: unknown variant") }
        let threadId = params["threadId"] as? String ?? ""
        let session = state.withLockedValue { $0.sessions[threadId] }
        switch method {
        case "initialize": reply(id, #"{"userAgent":"codex-tui/0.180.0 (Mac OS)","codexHome":"/c"}"#)
        case "thread/loaded/list":
            let ids = state.withLockedValue { $0.sessions.keys.sorted() }.map { "\"\($0)\"" }
            reply(id, #"{"data":[\#(ids.joined(separator: ","))],"nextCursor":null}"#)
        case "thread/unsubscribe":
            state.withLockedValue { _ = $0.followers.remove(threadId) }
            reply(id, #"{"status":"unsubscribed"}"#)
        case _ where session == nil: refuse(id, "no rollout found for thread id \(threadId)")
        case "thread/read":
            let receipt = session!.isUnread ? #"{"type":"turn","turnId":"t"}"# : "null"
            reply(id, #"{"thread":\#(session!.json),"readState":{"firstUnread":\#(receipt),"revision":"r"}}"#, late: true)
        case "thread/turns/list": reply(id, #"{"data":[\#(session!.turn == nil ? "" : session!.turnJson)]}"#, late: true)
        case "thread/resume":
            state.withLockedValue { _ = $0.followers.insert(threadId) }
            reply(id, #"{"thread":\#(session!.json),"model":"fake"}"#, late: true)
            // Like the real one: first the reply, then the requests still open.
            MultiThreadedEventLoopGroup.singleton.any().scheduleTask(in: state.withLockedValue(\.delay) + .milliseconds(5)) {
                for ask in self.state.withLockedValue({ $0.sessions[threadId]?.asks ?? [] }) { self.send(ask, in: threadId) }
            }
        case "turn/interrupt": interrupt(id, params["turnId"] as? String ?? "", session!)
        default: break
        }
    }

    private func interrupt(_ id: Any, _ turnId: String, _ session: Session) {
        switch state.withLockedValue(\.behavior) {
        case .drop: return drop()
        case .ignore: return
        case .finishFirst: change(session.id, announcing: false) { $0.turnStatus = "completed" }
        default: break
        }
        let current = state.withLockedValue { $0.sessions[session.id]! }
        guard current.isActive else { return refuse(id, "no active turn to interrupt") }
        guard current.turn == turnId else { return refuse(id, "expected active turn id \(turnId) but found another") }
        reply(id, "{}")
        finish(session.id, "interrupted", unread: false)
    }

    private func receiveAnswer(_ message: NSDictionary, _ text: String) {
        guard let askId = message["id"] as? Int, let result = message["result"] as? NSDictionary,
            Set(message.allKeys as? [String] ?? []) == ["id", "result"]
        else { return state.withLockedValue { $0.problems.append(text) } }
        // An answer to a request that is no longer there does nothing, and Codex does not say so.
        guard let session = state.withLockedValue({ $0.sessions.values.first { $0.asks.contains { $0.id == askId } } })
        else { return }
        let isRefusal = ["decline", "cancel"].contains(result["decision"] as? String)
        switch state.withLockedValue(\.behavior) {
        case .accept, .finishFirst: settle(askId, in: session.id, isRefusal: isRefusal)
        case .workSilently: settle(askId, in: session.id, isRefusal: isRefusal, silently: true)
        case .answeredFirst(let decision): answer(askId, in: session.id, decision)
        case .drop: drop()
        case .ignore: break
        }
    }

    private final class Handler: ChannelInboundHandler {
        typealias InboundIn = WebSocketFrame
        private let codex: FakeCodex
        init(_ codex: FakeCodex) { self.codex = codex }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            let frame = unwrapInboundIn(data)
            switch frame.opcode {
            case .text: codex.receive(String(buffer: frame.unmaskedData))
            case .ping:
                let pong = WebSocketFrame(fin: true, opcode: .pong, data: frame.unmaskedData)
                context.channel.writeAndFlush(pong, promise: nil)
            default: break
            }
        }
        func errorCaught(context: ChannelHandlerContext, error: any Error) { context.close(promise: nil) }
    }
}

extension FakeCodex.Ask {
    static let decisions = #"["accept",{"acceptWithExecpolicyAmendment":{"execpolicy_amendment":["pnpm","test"]}},"cancel"]"#

    static func command(
        _ command: String = "/bin/zsh -lc 'pnpm test'", id: Int = 0, decisions: String = decisions, more: String = "",
        in folder: String? = "/work/shop"
    ) -> Self {
        let text = String(decoding: try! JSONEncoder().encode(command), as: UTF8.self)
        return .init(
            id: id, method: "item/commandExecution/requestApproval",
            fields: #""kind":"command","environmentId":"local","reason":"Check the fix","command":\#(text),"cwd":\#(folder.map { "\"\($0)\"" } ?? "null"),"availableDecisions":\#(decisions)\#(more)"#,
            itemId: "step-\(id)")
    }

    static func edit(
        _ changes: String = #"[{"path":"/work/shop/a.txt","kind":{"type":"add"},"diff":"one\ntwo\n"}]"#, id: Int = 0,
        root: String = "null"
    ) -> Self {
        .init(
            id: id, method: "item/fileChange/requestApproval", fields: #""reason":null,"grantRoot":\#(root)"#,
            itemId: "step-\(id)", changes: changes)
    }

    static func question(_ questions: String = question, id: Int = 0) -> Self {
        .init(
            id: id, method: "item/tool/requestUserInput",
            fields: #""questions":\#(questions),"isBlocking":true,"autoResolutionMs":null"#, itemId: "step-\(id)")
    }

    static let question = """
        [{"id":"db","header":"Database","question":"Which database?","isOther":true,"isSecret":false,"options":[{"label":"PostgreSQL (Recommended)","description":"As today"},{"label":" SQLite ","description":"A file"}]}]
        """
}
