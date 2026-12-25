/// Everything the bridge can send to Codex.
///
/// Whoever opens Codex's socket can do everything the user can do, including running commands: there are no
/// separate permissions. This is why only `CodexLink` writes to it, and it accepts only the types in this file,
/// which are created only here. None of them carries a text chosen by the bridge: only ids and choices given by Codex.
struct CodexRequest<Reply: Decodable & Sendable>: Sendable {
    let method: String
    let params: any Encodable & Sendable

    fileprivate init(_ method: String, _ params: some Encodable & Sendable) {
        self.method = method
        self.params = params
    }
}

/// The answer to what an agent asks.
struct CodexAnswer: Encodable, Sendable {
    private enum Result: Encodable, Sendable {
        case decision(CodexDecision)
        case answers([String: [String]])

        private enum Keys: CodingKey { case decision, answers }
        private struct Labels: Encodable { let answers: [String] }

        func encode(to encoder: any Encoder) throws {
            var fields = encoder.container(keyedBy: Keys.self)
            switch self {
            case .decision(let decision): try fields.encode(decision, forKey: .decision)
            case .answers(let answers): try fields.encode(answers.mapValues(Labels.init), forKey: .answers)
            }
        }
    }

    let id: CodexRequestId
    private let result: Result

    /// Approves or declines.
    static func decision(_ decision: CodexDecision, to ask: CodexAsk) -> CodexAnswer {
        CodexAnswer(id: ask.id, result: .decision(decision))
    }

    /// For each question, the chosen labels.
    static func answers(_ answers: [String: [String]], to ask: CodexAsk) -> CodexAnswer {
        CodexAnswer(id: ask.id, result: .answers(answers))
    }
}

enum CodexRequests {
    /// The greeting. The name is the real one: Codex adds it to how it introduces itself to its servers.
    static var initialize: CodexRequest<CodexReplies.Greeting> {
        struct Params: Encodable {
            struct Client: Encodable {
                let name = "agent-knob"
                let title = "Agent Knob"
                let version = "1"
            }
            struct Capabilities: Encodable {
                /// Without it, Codex does not say which decisions can be made or what has not been looked at.
                let experimentalApi = true
                let requestAttestation = false
                /// The text the agent is writing is of no use here.
                let optOutNotificationMethods = [
                    "item/agentMessage/delta", "item/plan/delta", "item/reasoning/summaryTextDelta",
                    "item/reasoning/summaryPartAdded", "item/reasoning/textDelta", "thread/tokenUsage/updated",
                    "account/rateLimits/updated", "turn/diff/updated", "turn/plan/updated",
                ]
            }
            let clientInfo = Client()
            let capabilities = Capabilities()
        }
        return .init("initialize", Params())
    }

    /// The sessions loaded right now.
    static var loadedThreads: CodexRequest<CodexReplies.Loaded> { .init("thread/loaded/list", Nothing()) }

    /// How a session is now, without its messages.
    static func thread(_ id: String) -> CodexRequest<CodexReplies.Thread> { .init("thread/read", ThreadId(threadId: id)) }

    /// The last run of a session.
    static func lastTurn(of threadId: String) -> CodexRequest<CodexReplies.Turns> {
        struct Params: Encodable {
            let threadId: String
            let limit = 1
            let sortDirection = "desc"
            let itemsView = "summary"
        }
        return .init("thread/turns/list", Params(threadId: threadId))
    }

    /// Receives what a waiting session is asking, even if it had already asked it. It does not change its settings,
    /// because it does not name any. As long as it is followed it stays loaded, and another program can't open it:
    /// it must be left with `leave`.
    static func follow(_ threadId: String) -> CodexRequest<CodexReplies.Thread> {
        struct Params: Encodable {
            let threadId: String
            let excludeTurns = true
        }
        return .init("thread/resume", Params(threadId: threadId))
    }

    static func leave(_ threadId: String) -> CodexRequest<Nothing> {
        .init("thread/unsubscribe", ThreadId(threadId: threadId))
    }

    /// Stops a precise run: if another one has started in the meantime, Codex gives an error.
    static func interrupt(_ turnId: String, of threadId: String) -> CodexRequest<Nothing> {
        struct Params: Encodable {
            let threadId: String
            let turnId: String
        }
        return .init("turn/interrupt", Params(threadId: threadId, turnId: turnId))
    }

    struct Nothing: Codable, Sendable {}
    private struct ThreadId: Encodable, Sendable { let threadId: String }
}

/// What Codex replies.
enum CodexReplies {
    struct Greeting: Decodable, Sendable {
        /// Contains the version, after the name of whoever connected first: "codex-tui/0.180.0 (…)".
        var userAgent: String?
    }
    struct Loaded: Decodable, Sendable { var data: [String] }
    struct Thread: Decodable, Sendable {
        var thread: CodexThread
        var readState: CodexReadState?
    }
    struct Turns: Decodable, Sendable { var data: [CodexTurn] }
}
