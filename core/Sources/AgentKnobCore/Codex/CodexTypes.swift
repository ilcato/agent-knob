/// The messages of Codex's `app-server` that the bridge needs (0.180.0). The complete types are written by
/// `codex app-server generate-ts --experimental`; here there are only the fields in use. A state that the bridge
/// does not know does not bring down the connection.

/// The id of a Codex request: a number, or a text.
enum CodexRequestId: Codable, Hashable, Sendable {
    case number(Int)
    case text(String)

    init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let number = try? value.decode(Int.self) {
            self = .number(number)
        } else {
            self = .text(try value.decode(String.self))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .number(let number): try value.encode(number)
        case .text(let text): try value.encode(text)
        }
    }

    var description: String {
        switch self {
        case .number(let number): String(number)
        case .text(let text): text
        }
    }
}

/// A session loaded in the service.
struct CodexThread: Decodable, Sendable {
    enum Status: Decodable, Equatable, Sendable {
        case notLoaded, idle, systemError
        /// Working. `waits` if it is waiting for the user.
        case active(waits: Bool)
        case unknown

        private enum Keys: CodingKey { case type, activeFlags }

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: Keys.self)
            switch try fields.decode(String.self, forKey: .type) {
            case "notLoaded": self = .notLoaded
            case "idle": self = .idle
            case "systemError": self = .systemError
            case "active":
                let flags = try fields.decodeIfPresent([String].self, forKey: .activeFlags) ?? []
                self = .active(waits: flags.contains { $0 == "waitingOnApproval" || $0 == "waitingOnUserInput" })
            default: self = .unknown
            }
        }
    }

    var id: String
    /// The user's first message.
    var preview: String?
    var name: String?
    var cwd: String?
    /// Only for a subagent.
    var parentThreadId: String?
    var updatedAt: Double?
    var status: Status
}

/// What has not been looked at yet. If it is missing, Codex does not say.
struct CodexReadState: Decodable, Sendable {
    struct Position: Decodable, Sendable {}
    var firstUnread: Position?
}

/// A run: from the user's message to the reply.
struct CodexTurn: Decodable, Sendable {
    struct Failure: Decodable, Sendable { var message: String? }

    var id: String
    /// completed, interrupted, failed or inProgress.
    var status: String
    var error: Failure?
    /// Epoch seconds.
    var startedAt: Double?
    var completedAt: Double?
    var durationMs: Double?
    var items: [CodexItem]?

    var isRunning: Bool { status == "inProgress" }
}

/// A step of a run.
struct CodexItem: Decodable, Sendable {
    var type: String
    var id: String?
    /// Of a command or a file change: inProgress, completed, failed or declined.
    var status: String?
    /// Of a message from the agent.
    var text: String?
    /// Of a file change.
    var changes: [CodexChange]?
}

/// A change to a file, as the agent wants to make it.
struct CodexChange: Codable, Equatable, Sendable {
    struct Kind: Codable, Equatable, Sendable {
        /// add, delete or update.
        var type: String
        var movePath: String?

        private enum CodingKeys: String, CodingKey {
            case type
            case movePath = "move_path"
        }
    }

    var path: String
    var kind: Kind
    /// For a new or removed file, its contents; otherwise the differences.
    var diff: String
}

/// A decision that Codex lists among the possible ones. It goes back to it just as it was.
enum CodexDecision: Codable, Equatable, Sendable {
    case accept, acceptForSession, decline, cancel
    /// From here on it approves by itself the commands that start like this.
    case acceptAlways(prefix: [String])
    /// The bridge does not know what it would do: it does not offer it.
    case other

    private enum Keys: CodingKey { case acceptWithExecpolicyAmendment }
    private struct Amendment: Codable {
        var execpolicy_amendment: [String]
    }

    init(from decoder: any Decoder) throws {
        if let name = try? decoder.singleValueContainer().decode(String.self) {
            self =
                switch name {
                case "accept": .accept
                case "acceptForSession": .acceptForSession
                case "decline": .decline
                case "cancel": .cancel
                default: .other
                }
            return
        }
        let amendment = try? decoder.container(keyedBy: Keys.self)
            .decode(Amendment.self, forKey: .acceptWithExecpolicyAmendment)
        self = amendment.map { .acceptAlways(prefix: $0.execpolicy_amendment) } ?? .other
    }

    func encode(to encoder: any Encoder) throws {
        if case .acceptAlways(let prefix) = self {
            var fields = encoder.container(keyedBy: Keys.self)
            return try fields.encode(
                Amendment(execpolicy_amendment: prefix), forKey: .acceptWithExecpolicyAmendment)
        }
        var value = encoder.singleValueContainer()
        try value.encode(name)
    }

    /// What it is called in the knob's protocol.
    var name: String {
        switch self {
        case .accept: "accept"
        case .acceptForSession: "acceptForSession"
        case .acceptAlways: "acceptAlways"
        case .decline: "decline"
        case .cancel: "cancel"
        case .other: "?"
        }
    }

    var isRefusal: Bool { self == .decline || self == .cancel }
}

/// What an agent asks the user.
struct CodexAsk: Encodable, Sendable {
    enum Kind: String, Encodable, Sendable {
        case command, fileChange, question
        /// Additional permissions, and requests from an MCP server: visible, but answered from the computer.
        case permission, elicitation

        init?(method: String) {
            switch method {
            case "item/commandExecution/requestApproval": self = .command
            case "item/fileChange/requestApproval": self = .fileChange
            case "item/tool/requestUserInput": self = .question
            case "item/permissions/requestApproval": self = .permission
            case "mcpServer/elicitation/request": self = .elicitation
            default: return nil
            }
        }
    }

    struct Question: Codable, Sendable {
        struct Option: Codable, Sendable {
            var label: String
            var description: String?
        }
        var id: String
        var header: String?
        var question: String
        var isOther: Bool?
        var isSecret: Bool?
        var options: [Option]?
    }

    struct Details: Codable, Sendable {
        var threadId: String
        var turnId: String?
        var itemId: String?
        /// Epoch milliseconds.
        var startedAtMs: Double?
        var reason: String?
        // Of a command.
        /// "command" if it is a command to run. The others are a text to type into an open terminal, or a command that
        /// only a person can approve.
        var kind: String?
        var approvalId: String?
        var environmentId: String?
        var command: String?
        /// Where the command starts.
        var cwd: String?
        var availableDecisions: [CodexDecision]?
        /// Present if something else is granted together with the command.
        var networkApprovalContext: Present?
        var additionalPermissions: Present?
        // Of a file change.
        /// The folder that could be written to from here on.
        var grantRoot: String?
        // Of a question.
        var questions: [Question]?
        // Of an MCP server.
        var message: String?
    }

    /// A field for which only its presence matters.
    struct Present: Codable, Sendable {
        init(from decoder: any Decoder) throws {}
        func encode(to encoder: any Encoder) throws {
            var value = encoder.singleValueContainer()
            try value.encode(true)
        }
    }

    let id: CodexRequestId
    let kind: Kind
    let details: Details
    /// The file changes arrive separately, before the request. nil if the bridge has not seen them.
    var changes: [CodexChange]?

    var threadId: String { details.threadId }
}
