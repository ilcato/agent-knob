import Foundation

/// A session, as given by `claude agents --json --all` (2.1.355).
struct ClaudeSession: Decodable, Equatable, Sendable {
    /// Missing if it is not running, like a background one that has finished.
    var pid: Int?
    var sessionId: String
    var name: String?
    var cwd: String?
    /// idle, busy or waiting.
    var status: String?
    /// Epoch milliseconds.
    var startedAt: Double?

    var isWaiting: Bool { status == "waiting" }
}

/// What Claude Code gives the hook when it asks for a permission.
struct ClaudeRequest: Decodable, Sendable {
    var sessionId: String
    /// Only for a subagent.
    var agentId: String?
    /// Where the session is now: that is where a command starts.
    var cwd: String?
    var toolName: String
    var toolInput: JSONValue

    private enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case agentId = "agent_id"
        case cwd
        case toolName = "tool_name"
        case toolInput = "tool_input"
    }
}

/// A Claude Code request that the bridge has received.
struct ClaudeAsk: Sendable {
    /// Different for every request, as long as the bridge is running.
    let number: Int
    let request: ClaudeRequest
    /// When it arrived, in epoch milliseconds: to be shown.
    let askedAt: Double
    /// When it arrived, on the bridge's clock (`ClaudeSource.now`): to be compared.
    var arrivedAt = 0.0
    /// It would write over a file that already exists.
    var isOverwriting = false
    /// Where the command starts, if it is not the folder the session is shown with on the knob.
    var otherFolder: String?
}

/// The decision that the hook gives Claude Code.
enum ClaudeDecision: Sendable {
    case allow
    /// The agent knows and continues.
    case deny
    /// The agent stops, as with Esc in the terminal.
    case cancel
    /// The answers to the questions, which go back together with the request's data.
    case answers([String: String], to: JSONValue)

    func output() throws -> Data {
        var decision: [String: JSONValue]
        switch self {
        case .allow: decision = ["behavior": .string("allow")]
        case .deny, .cancel:
            // The agent reads it, not the user.
            decision = ["behavior": .string("deny"), "message": .string("The user declined this request.")]
            if case .cancel = self { decision["interrupt"] = .bool(true) }
        case .answers(let answers, let input):
            guard case .object(var fields) = input else { throw EncodingError.invalidValue(input, .init(codingPath: [], debugDescription: "")) }
            fields["answers"] = .object(answers.mapValues(JSONValue.string))
            decision = ["behavior": .string("allow"), "updatedInput": .object(fields)]
        }
        return try JSONText.encode([
            "hookSpecificOutput": JSONValue.object([
                "hookEventName": .string("PermissionRequest"), "decision": .object(decision),
            ])
        ])
    }
}
