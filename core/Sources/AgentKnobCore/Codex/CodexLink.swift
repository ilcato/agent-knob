import Foundation

/// Codex responded with an error. The text may contain that of a command: it must not go into the log.
struct CodexRefusal: Error { let code: Int }

/// A request that was never sent: the connection was already closed.
struct CodexNotSent: Error {}

/// A request whose outcome will never be known.
struct CodexConnectionLost: Error {}

/// What Codex reports without being asked.
enum CodexEvent: Sendable {
    /// The state of a session changed.
    case status(CodexThread.Status, threadId: String)
    /// Something else changed: it must be reread.
    case changed(threadId: String)
    case closed(threadId: String)
    case ask(CodexAsk)
    /// Somebody answered that request, from here or from another terminal.
    case resolved(CodexRequestId, threadId: String)
    /// The file changes that a step wants to make.
    case changes([CodexChange], itemId: String, threadId: String)
    /// A step is making progress.
    case progress(itemId: String)
    /// A step finished: completed, failed or declined.
    case ended(itemId: String, status: String)
}

/// The connection to Codex's `app-server`: JSON-RPC over WebSocket, on its local socket. It sends only what is in
/// `CodexRequests`.
@BridgeActor
final class CodexLink {
    private static let pingInterval = Duration.seconds(15)

    private struct Pending {
        let decode: (Data) throws -> any Sendable
        let finish: (Result<any Sendable, any Error>) -> Void
    }

    private let socket: WebSocketConnection
    private let onEvent: @BridgeActor (CodexEvent) -> Void
    private var pending: [Int: Pending] = [:]
    private var nextId = 1
    private var isClosed = false
    private var isAlive = true

    init(_ socket: WebSocketConnection, onEvent: @escaping @BridgeActor (CodexEvent) -> Void) {
        self.socket = socket
        self.onEvent = onEvent
    }

    /// Receives messages until the connection goes down: then it throws the reason.
    func run() async throws -> Never {
        let heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try await Task.sleep(for: Self.pingInterval, clock: .suspending)
                self?.checkAlive()
            }
        }
        defer {
            heartbeat.cancel()
            isClosed = true
            for request in pending.values { request.finish(.failure(CodexConnectionLost())) }
            pending = [:]
        }
        _ = try await socket.receive { try receive($0) } onPong: { isAlive = true }
        throw LocalSocketError.closed
    }

    private func checkAlive() {
        guard isAlive else { return close() }
        isAlive = false
        socket.ping()
    }

    func close() {
        isClosed = true
        socket.terminate()
    }

    // MARK: What gets sent

    private struct Call: Encodable {
        let id: Int
        let method: String
        let params: any Encodable

        private enum Keys: CodingKey { case id, method, params }
        func encode(to encoder: any Encoder) throws {
            var fields = encoder.container(keyedBy: Keys.self)
            try fields.encode(id, forKey: .id)
            try fields.encode(method, forKey: .method)
            try params.encode(to: fields.superEncoder(forKey: .params))
        }
    }

    /// `CodexNotSent` means that nothing reached Codex, `CodexRefusal` that it responded with an error.
    /// With any other error it may have carried out the request.
    func call<Reply>(_ request: CodexRequest<Reply>, within limit: Duration = .seconds(10)) async throws -> Reply {
        guard !isClosed else { throw CodexNotSent() }
        let id = nextId
        nextId += 1
        let timeout = Task {
            try await Task.sleep(for: limit)
            pending.removeValue(forKey: id)?.finish(.failure(CodexConnectionLost()))
        }
        defer { timeout.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = Pending {
                try JSONDecoder().decode(Response<Reply>.self, from: $0).result
            } finish: { result in
                // `decode` always gives a `Reply`.
                continuation.resume(with: result.map { $0 as! Reply })
            }
            do {
                try socket.send(Call(id: id, method: request.method, params: request.params))
            } catch {
                pending.removeValue(forKey: id)?.finish(.failure(CodexNotSent()))
            }
        }
    }

    /// After Codex's greeting the bridge confirms: from here on Codex sends the updates.
    func greet() async throws -> CodexReplies.Greeting {
        struct Initialized: Encodable { let method = "initialized" }
        let greeting = try await call(CodexRequests.initialize)
        try socket.send(Initialized())
        return greeting
    }

    /// Sends an answer, only once. Codex does not confirm it: `CodexEvent.resolved` tells.
    /// false if it was not sent.
    func send(_ answer: CodexAnswer) -> Bool {
        guard !isClosed else { return false }
        return (try? socket.send(answer)) != nil
    }

    // MARK: What is received

    private struct Response<Reply: Decodable>: Decodable { let result: Reply }

    private struct Envelope: Decodable {
        struct Failure: Decodable { let code: Int? }
        let id: CodexRequestId?
        let method: String?
        let error: Failure?
    }

    private struct Message<Params: Decodable>: Decodable { let params: Params }

    private struct Notice: Decodable {
        struct Thread: Decodable { let id: String }
        let threadId: String?
        /// In `thread/started`.
        let thread: Thread?
        let status: CodexThread.Status?
        let requestId: CodexRequestId?
        let item: CodexItem?
        let itemId: String?
        let changes: [CodexChange]?
    }

    private func receive(_ data: Data) throws {
        isAlive = true
        let json = JSONText.repairingSurrogates(data)
        let envelope = try JSONDecoder().decode(Envelope.self, from: json)
        guard let method = envelope.method else { return try finish(envelope, json) }
        if let id = envelope.id { return ask(id, method, json) }
        notice(method, json)
    }

    private func finish(_ envelope: Envelope, _ json: Data) throws {
        guard case .number(let id) = envelope.id, let request = pending.removeValue(forKey: id) else { return }
        if let error = envelope.error { return request.finish(.failure(CodexRefusal(code: error.code ?? 0))) }
        request.finish(Result { try request.decode(json) })
    }

    /// An agent is asking something. What the bridge does not know it leaves to the others: responding, even just
    /// with an error, would take the request away from the terminal.
    private func ask(_ id: CodexRequestId, _ method: String, _ json: Data) {
        guard let kind = CodexAsk.Kind(method: method),
            let details = try? JSONDecoder().decode(Message<CodexAsk.Details>.self, from: json).params
        else { return }
        onEvent(.ask(CodexAsk(id: id, kind: kind, details: details)))
    }

    private func notice(_ method: String, _ json: Data) {
        // A notification that can't be read must not break the connection.
        guard Self.notices.contains(method),
            let notice = try? JSONDecoder().decode(Message<Notice>.self, from: json).params
        else { return }
        if let threadId = notice.threadId ?? notice.thread?.id {
            switch method {
            case "thread/status/changed": if let status = notice.status { onEvent(.status(status, threadId: threadId)) }
            case "thread/closed": onEvent(.closed(threadId: threadId))
            case "serverRequest/resolved": if let id = notice.requestId { onEvent(.resolved(id, threadId: threadId)) }
            case "thread/started", "thread/name/updated", "thread/readState/changed", "turn/completed":
                onEvent(.changed(threadId: threadId))
            default: break
            }
        }
        guard let itemId = notice.item?.id ?? notice.itemId else { return }
        if let changes = notice.item?.changes ?? notice.changes, let threadId = notice.threadId {
            onEvent(.changes(changes, itemId: itemId, threadId: threadId))
        }
        switch method {
        case "item/completed": onEvent(.ended(itemId: itemId, status: notice.item?.status ?? "completed"))
        case "item/commandExecution/outputDelta": onEvent(.progress(itemId: itemId))
        default: break
        }
    }

    private static let notices: Set = [
        "thread/status/changed", "thread/closed", "serverRequest/resolved", "thread/started", "thread/name/updated",
        "thread/readState/changed", "turn/completed", "item/started", "item/completed", "item/fileChange/patchUpdated",
        "item/commandExecution/outputDelta",
    ]
}
