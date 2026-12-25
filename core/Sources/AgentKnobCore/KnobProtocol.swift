/// Bridge <-> knob protocol (v2). JSON messages over an encrypted WebSocket, one per frame.
/// Full description and examples: docs/protocol.md. Keep the two files aligned.
///
/// No text is written by the bridge: the knob decides the language of the interface.
public enum KnobProtocol {
    public static let version = 2

    /// Limits guaranteed by the bridge: the knob sizes its memory on these values.
    public enum Limits {
        public static let threads = 24
        public static let waiting = 16
        public static let options = 8
        public static let questions = 4
        /// Characters (not bytes) of the short texts: titles, labels, main line.
        public static let shortText = 160
        /// Characters of the long texts: full command, text of the question.
        public static let longText = 4000
        public static let revision = 64
    }

    /// Close codes of the WebSocket, which the knob can tell apart.
    enum Close {
        static let badHello = 4400
        static let badProtocol = 4426
    }
}

/// Brief status of an agent, for the Dial.
public enum ThreadStatus: String, Codable, Sendable {
    case idle, running, waiting, done, error
}

/// Where the data comes from and whether it is up to date.
public enum SourceStatus: String, Codable, Sendable {
    /// The state is current.
    case online
    /// A program isn't responding: the state is the last one received.
    case offline
    /// No program is connected, or one must be connected again.
    case unpaired
    /// Fake data of the demo mode.
    case demo
}

// An optional field that is nil doesn't appear in the message.

public struct ThreadSummary: Codable, Equatable, Sendable {
    public var id: String
    public var project: String
    public var title: String
    /// Agent that runs it, for example "claude" or "codex". Empty if `origin` already says it.
    public var provider: String
    /// The program it comes from, to be shown as is, for example "T3". `Hub` writes it, only if
    /// more than one is visible: otherwise there is nothing to tell apart.
    public var origin: String?
    public var status: ThreadStatus
    /// true if it has finished and you haven't looked at it yet.
    public var unread: Bool?
    /// Since when it has been in this status (ISO date), if known.
    public var since: String?
    /// With `error`: the error message.
    public var statusDetail: String?
    /// With `done`: the agent's last message and the duration of the last turn.
    public var lastMessage: String?
    public var durationMs: Int?
    /// With `running`, if the bridge can stop it: it identifies the run in progress and changes
    /// with the next one, so that a run other than the one seen isn't stopped.
    public var stopId: String?

    public init(
        id: String, project: String, title: String, provider: String, origin: String? = nil, status: ThreadStatus,
        unread: Bool? = nil, since: String? = nil, statusDetail: String? = nil,
        lastMessage: String? = nil, durationMs: Int? = nil, stopId: String? = nil
    ) {
        self.id = id
        self.project = project
        self.title = title
        self.provider = provider
        self.origin = origin
        self.status = status
        self.unread = unread
        self.since = since
        self.statusDetail = statusDetail
        self.lastMessage = lastMessage
        self.durationMs = durationMs
        self.stopId = stopId
    }
}

public struct ApprovalOption: Codable, Equatable, Sendable {
    /// Absent for the standard options: the knob uses its own text for `decision`.
    public var label: String?
    /// accept, acceptForSession, acceptAlways, decline or cancel, as in T3.
    public var decision: String
    /// The knob asks for a stronger confirmation (long press).
    public var warning: String?

    public init(label: String? = nil, decision: String, warning: String? = nil) {
        self.label = label
        self.decision = decision
        self.warning = warning
    }
}

public struct QuestionOption: Codable, Equatable, Sendable {
    public var label: String
    public var description: String?

    public init(label: String, description: String? = nil) {
        self.label = label
        self.description = description
    }
}

public struct Question: Codable, Equatable, Sendable {
    public var id: String
    public var header: String
    public var question: String
    public var options: [QuestionOption]
    public var multiSelect: Bool?
    /// With `multiSelect`: how many options must be chosen at least.
    public var minSelections: Int?
    /// true if it can also be answered with free text (only from the computer).
    public var allowCustomAnswer: Bool?

    public init(
        id: String, header: String, question: String, options: [QuestionOption],
        multiSelect: Bool? = nil, minSelections: Int? = nil, allowCustomAnswer: Bool? = nil
    ) {
        self.id = id
        self.header = header
        self.question = question
        self.options = options
        self.multiSelect = multiSelect
        self.minSelections = minSelections
        self.allowCustomAnswer = allowCustomAnswer
    }
}

/// A request that is waiting for you.
public struct WaitingItem: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case approval, question }

    public var type: Kind
    public var requestId: String
    /// Always a thread present in `threads`.
    public var threadId: String
    /// Since when it has been waiting (ISO date), if known.
    public var createdAt: String?
    /// true if it can't be answered from the knob: it is visible, but it is answered from the computer.
    public var readOnly: Bool?
    /// It changes every time what the request shows changes, and comes back with the answer: this way a
    /// text other than the one read isn't approved. If it is missing, the request can't be answered.
    public var revision: String?
    /// true if a text was cut at the limits of the protocol.
    public var truncated: Bool?

    // Only for `approval`.

    /// Type of request: command, file-change, file-read, permission, mcp-elicitation; unknown if the
    /// program doesn't say what the agent is asking.
    public var kind: String?
    /// Main line: the command, the file or the request in short. Empty if the agent doesn't say.
    public var summary: String?
    /// The text to approve, in full.
    public var detail: String?
    /// Why the agent is asking, if it says so.
    public var reason: String?
    public var options: [ApprovalOption]?

    // Only for `question`.

    /// Empty if it can be read only on the computer.
    public var questions: [Question]?

    public static func approval(
        requestId: String, threadId: String, createdAt: String?, kind: String, summary: String,
        detail: String? = nil, reason: String? = nil, options: [ApprovalOption],
        readOnly: Bool? = nil, truncated: Bool? = nil
    ) -> WaitingItem {
        WaitingItem(
            type: .approval, requestId: requestId, threadId: threadId, createdAt: createdAt,
            readOnly: readOnly, truncated: truncated, kind: kind, summary: summary,
            detail: detail, reason: reason, options: options)
    }

    public static func question(
        requestId: String, threadId: String, createdAt: String?, questions: [Question],
        readOnly: Bool? = nil, truncated: Bool? = nil
    ) -> WaitingItem {
        WaitingItem(
            type: .question, requestId: requestId, threadId: threadId, createdAt: createdAt,
            readOnly: readOnly, truncated: truncated, questions: questions)
    }
}

/// The complete state to show.
struct KnobState: Encodable, Equatable, Sendable {
    let type = "state"
    var source: SourceStatus
    /// With `offline` and `unpaired`: the program that isn't responding, or that must be connected
    /// again. Missing if none is connected.
    var sourceName: String?
    var threads: [ThreadSummary]
    var waiting: [WaitingItem]

    private enum CodingKeys: CodingKey { case type, source, sourceName, threads, waiting }
}

/// One-time event that makes the knob play a sound and vibrate.
struct KnobAlert: Encodable, Equatable, Sendable {
    enum Kind: String, Encodable { case approval, question, done, error }

    let type = "alert"
    var kind: Kind
    var threadId: String
    var requestId: String?

    private enum CodingKeys: CodingKey { case type, kind, threadId, requestId }
}

/// Answer to the greeting. The bridge repeats it every hour to correct the clock.
struct BridgeHello: Encodable, Sendable {
    let type = "hello"
    let `protocol` = KnobProtocol.version
    var bridge: String
    /// The computer's time: Unix seconds, and the minutes to add to get the local time.
    var time: Int
    var utcOffsetMin: Int

    private enum CodingKeys: CodingKey { case type, `protocol`, bridge, time, utcOffsetMin }
}

/// What became of an answer or of a stop sent by the knob.
struct KnobResult: Encodable, Sendable {
    enum Code: String, Encodable {
        /// The request has already been resolved elsewhere, or the run to stop had already finished.
        case resolved
        /// The request, or the run to stop, is no longer the one the knob showed.
        case changed
        /// The bridge can't answer this request.
        case readOnly = "read_only"
        /// The agent's program can't be reached.
        case offline
        case error
    }

    let type = "result"
    /// nil for a stop.
    var requestId: String?
    /// The one of the message it refers to.
    var responseId: Int?
    var ok: Bool
    var code: Code?
    /// With `offline`: the program that can't be reached, written as in `ThreadSummary`.
    var origin: String?

    private enum CodingKeys: CodingKey { case type, requestId, responseId, ok, code, origin }
}

/// An answer from the user. The knob sends it only once.
public struct KnobAnswer: Equatable, Sendable {
    public enum Choice: Equatable, Sendable {
        case decision(String)
        /// For every question, the `label` values chosen.
        case answers([String: Selection])
    }

    public enum Selection: Equatable, Sendable {
        case one(String)
        /// With `multiSelect`, even for a single choice.
        case many([String])
    }

    public var requestId: String
    public var threadId: String
    /// The one of the request shown when the user confirmed.
    public var revision: String
    public var choice: Choice
}

/// The user wants to stop a working agent. This message too is sent only once.
public struct KnobStop: Equatable, Sendable {
    public var threadId: String
    /// The one shown when the user confirmed.
    public var stopId: String
}

/// What the user confirmed on the knob.
enum KnobCommand: Equatable, Sendable {
    case answer(KnobAnswer)
    case stop(KnobStop)
}

/// A message from the knob: `hello`, `respond`, `answer` or `stop`. A field that is missing or can't be
/// read stays nil: whoever uses it decides.
struct KnobMessage: Decodable {
    var type: String
    var `protocol`: Int?
    var device: String?
    var firmware: String?
    var requestId: String?
    var responseId: Int?
    /// nil if something needed to carry it out is missing.
    var command: KnobCommand?

    private enum CodingKeys: CodingKey {
        case type, `protocol`, device, firmware, requestId, responseId, threadId, revision, decision, answers, stopId
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) -> String? { try? fields.decode(String.self, forKey: key) }
        type = try fields.decode(String.self, forKey: .type)
        `protocol` = try? fields.decode(Int.self, forKey: .protocol)
        device = text(.device)
        firmware = text(.firmware)
        requestId = text(.requestId)
        responseId = try? fields.decode(Int.self, forKey: .responseId)
        let threadId = text(.threadId)
        if type == "stop", let threadId, let stopId = text(.stopId) {
            command = .stop(KnobStop(threadId: threadId, stopId: stopId))
        }
        let choice: KnobAnswer.Choice? =
            switch type {
            case "respond": text(.decision).map { .decision($0) }
            case "answer":
                (try? fields.decode([String: KnobAnswer.Selection].self, forKey: .answers)).map { .answers($0) }
            default: nil
            }
        guard let choice, let requestId, let threadId else { return }
        // Without `revision` there is no way to know what the user read: none of them is empty.
        command = .answer(
            KnobAnswer(requestId: requestId, threadId: threadId, revision: text(.revision) ?? "", choice: choice))
    }
}

extension KnobAnswer.Selection: Codable {
    public init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let one = try? value.decode(String.self) {
            self = .one(one)
        } else {
            self = .many(try value.decode([String].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .one(let label): try value.encode(label)
        case .many(let labels): try value.encode(labels)
        }
    }
}
