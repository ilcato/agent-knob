import Foundation

/// A request that was never sent: the connection was already closed.
struct T3NotSent: Error {}

/// T3 didn't respond in time.
struct T3TimedOut: Error {}

/// A request sent to T3 whose outcome will never be known.
struct T3ConnectionLost: Error {}

/// Minimal client for T3 Code's RPCs over WebSocket: the JSON format of `effect/rpc` 4.2 (Request,
/// Ack, Chunk, Exit, Defect, Ping, Pong).
@BridgeActor
final class T3Rpc {
    /// The server sends a sign of life every 20 s if it has nothing else to say.
    private static let silenceTimeout = Duration.seconds(50)

    private struct Pending {
        /// The type of the values: every element of the stream, or the result.
        let type: any (Decodable & Sendable).Type
        /// Only for streams.
        let onValue: ((any Decodable) -> Void)?
        let finish: (Result<any Decodable, any Error>) -> Void
    }

    private struct Empty: Decodable {}

    private let socket: WebSocketConnection
    private var pending: [String: Pending] = [:]
    private var nextId = 1
    /// The connection has ended: from then on no request would get a response.
    private var isClosed = false
    private var lastMessage = SuspendingClock.now

    init(_ socket: WebSocketConnection) {
        self.socket = socket
    }

    /// Receives the messages until the connection drops: then it throws the reason.
    func run() async throws -> Never {
        let watchdog = Task { [weak self] in
            while let deadline = self?.lastMessage.advanced(by: Self.silenceTimeout) {
                if deadline <= .now { self?.socket.terminate() }
                try await Task.sleep(until: max(deadline, .now + .seconds(1)), clock: .suspending)
            }
        }
        defer { watchdog.cancel() }
        do {
            let code = try await socket.receive { try receive($0) }
            throw T3Error.unexpected("connection to T3 closed (\(code))")
        } catch {
            isClosed = true
            for request in pending.values { request.finish(.failure(T3ConnectionLost())) }
            pending = [:]
            throw error
        }
    }

    /// `T3NotSent` means that nothing reached T3, `T3Error.failed` and `.missingPermission` that it
    /// responded with an error. With any other error it may have executed the request.
    ///
    /// - Parameter limit: how long to wait for the response. Only for reads: for a command that timed out
    ///   there would be no way to know whether it was executed.
    func call<Value: Decodable & Sendable>(
        _ tag: String, _ payload: some Encodable, returning type: Value.Type, within limit: Duration? = nil
    ) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            let id = request(tag, payload, type: type, onValue: nil) { result in
                continuation.resume(with: result.flatMap { value in
                    (value as? Value).map(Result.success)
                        ?? .failure(T3Error.unexpected("unrecognized response from T3"))
                })
            }
            guard let limit else { return }
            Task { [weak self] in
                try? await Task.sleep(for: limit)
                self?.pending.removeValue(forKey: id)?.finish(.failure(T3TimedOut()))
            }
        }
    }

    /// Delivers the values of a stream, in order; returns when the server ends it.
    func subscribe<Value: Decodable & Sendable>(
        _ tag: String, _ payload: some Encodable, onValue: @escaping @BridgeActor (Value) -> Void
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            request(tag, payload, type: Value.self) { value in
                if let value = value as? Value { onValue(value) }
            } finish: { result in
                continuation.resume(with: result.map { _ in })
            }
        }
    }

    func close() { socket.terminate() }

    // MARK: Messages

    private struct Request<Payload: Encodable>: Encodable {
        let _tag = "Request"
        let id: String
        let tag: String
        let payload: Payload
        let headers: [String] = []
    }

    private struct Ack: Encodable {
        let _tag = "Ack"
        let requestId: String
    }

    @discardableResult
    private func request(
        _ tag: String, _ payload: some Encodable, type: any (Decodable & Sendable).Type,
        onValue: ((any Decodable) -> Void)?, finish: @escaping (Result<any Decodable, any Error>) -> Void
    ) -> String {
        let id = String(nextId)
        nextId += 1
        guard !isClosed else {
            finish(.failure(T3NotSent()))
            return id
        }
        pending[id] = Pending(type: type, onValue: onValue, finish: finish)
        do {
            try socket.send(Request(id: id, tag: tag, payload: payload))
        } catch {
            // The message couldn't be written.
            pending[id] = nil
            finish(.failure(T3NotSent()))
        }
        return id
    }

    private func receive(_ data: Data) throws {
        lastMessage = .now
        let json = JSONText.repairingSurrogates(data)
        let decoder = JSONDecoder()
        decoder.userInfo[.valueTypes] = pending.mapValues { ValueType(type: $0.type, isStream: $0.onValue != nil) }
        // The server can group several messages in a list.
        let isList = json.first { !" \t\r\n".utf8.contains($0) } == UInt8(ascii: "[")
        let messages =
            isList ? try decoder.decode([Message].self, from: json) : [try decoder.decode(Message.self, from: json)]
        for message in messages { try handle(message) }
    }

    private func handle(_ message: Message) throws {
        if message.tag == "Defect" {
            // A defect concerns the whole connection: start again from scratch.
            throw T3Error.unexpected("T3 reported a defect")
        }
        guard let id = message.requestId, let request = pending[id] else { return }
        switch message.content {
        case .chunk(let values):
            for value in values { request.onValue?(value) }
            try socket.send(Ack(requestId: id))
        case .success(let value):
            pending[id] = nil
            request.finish(.success(value))
        case .failure(let reason):
            pending[id] = nil
            request.finish(.failure(reason))
        case nil:
            break
        }
    }

    fileprivate struct ValueType: Sendable {
        let type: any (Decodable & Sendable).Type
        let isStream: Bool
    }

    private struct Message: Decodable {
        enum Content {
            case chunk([any Decodable])
            case success(any Decodable)
            case failure(T3Error)
        }

        let tag: String
        let requestId: String?
        /// Missing in messages that don't respond to a request in progress.
        let content: Content?

        private enum Keys: String, CodingKey {
            case tag = "_tag"
            case requestId, values, exit
        }
        private enum ExitKeys: String, CodingKey {
            case tag = "_tag"
            case value, cause
        }

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: Keys.self)
            tag = try fields.decode(String.self, forKey: .tag)
            requestId =
                (try? fields.decode(String.self, forKey: .requestId))
                ?? (try? fields.decode(Int.self, forKey: .requestId)).map(String.init)
            let types = decoder.userInfo[.valueTypes] as? [String: ValueType]
            guard let requestId, let expected = types?[requestId] else {
                content = nil
                return
            }
            switch tag {
            case "Chunk":
                var list = try fields.nestedUnkeyedContainer(forKey: .values)
                var values: [any Decodable] = []
                while !list.isAtEnd { values.append(try list.decode(expected.type)) }
                content = .chunk(values)
            case "Exit":
                let exit = try fields.nestedContainer(keyedBy: ExitKeys.self, forKey: .exit)
                if try exit.decode(String.self, forKey: .tag) == "Success" {
                    // The result of a stream is of no use.
                    if expected.isStream {
                        content = .success(Empty())
                    } else {
                        content = .success(try exit.decode(expected.type, forKey: .value))
                    }
                } else {
                    let cause = (try? exit.decode([Cause].self, forKey: .cause))?.first
                    let text = cause?.text ?? "unknown error"
                    content = .failure(
                        cause?.tag == "EnvironmentAuthorizationError"
                            ? .missingPermission(text) : .failed(tag: cause?.tag ?? "?", text))
                }
            default:
                content = nil
            }
        }
    }

    /// An error from T3, without pouring whole structures into the log.
    private struct Cause: Decodable {
        let tag: String?
        let text: String?

        private struct Detail: Decodable {
            let tag: String?
            let text: String?
            private enum Keys: String, CodingKey {
                case tag = "_tag"
                case message
            }
            init(from decoder: any Decoder) throws {
                if let text = try? decoder.singleValueContainer().decode(String.self) {
                    self.tag = nil
                    self.text = text
                    return
                }
                let fields = try decoder.container(keyedBy: Keys.self)
                tag = try? fields.decode(String.self, forKey: .tag)
                let parts = [Keys.tag, .message].compactMap { try? fields.decode(String.self, forKey: $0) }
                text = parts.isEmpty ? nil : parts.joined(separator: ": ")
            }
        }
        private enum Keys: CodingKey { case error, defect }

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: Keys.self)
            let detail =
                (try? fields.decode(Detail.self, forKey: .error)) ?? (try? fields.decode(Detail.self, forKey: .defect))
            tag = detail?.tag
            text = detail?.text
        }
    }
}

extension CodingUserInfoKey {
    fileprivate static let valueTypes = CodingUserInfoKey(rawValue: "valueTypes")!
}
