// Only the fields used, copied from packages/contracts/src/{orchestrationV2,orchestrationProject,
// providerPolicy}.ts of pingdotgg/t3code (v0.1.17). What T3 can omit is optional.

struct T3Project: Decodable, Sendable {
    var id: String
    var title: String
}

struct T3Thread: Decodable, Sendable {
    struct PendingRequest: Decodable, Sendable {
        var id: String
        var kind: String
        var createdAt: String
    }
    struct Message: Decodable, Sendable {
        var role: String
        var text: String
    }
    struct BackgroundTask: Decodable, Sendable {
        var needsUserAction: Bool?
    }
    struct Lineage: Decodable, Sendable {
        var parentThreadId: String?
        var relationshipToParent: String?
        var sideChat: Bool?
        var workflowStep: Bool?
    }

    var id: String
    var projectId: String
    var title: String
    var providerInstanceId: String
    var creationSource: String?
    var status: String
    var activityRunStatus: String?
    var activityRunStartedAt: String?
    var latestRunStartedAt: String?
    var latestRunCompletedAt: String?
    var latestRunQuiet: Bool?
    var latestRunId: String?
    /// The run `latestRunId` has already been asked to stop.
    var latestRunStopRequested: Bool?
    /// The run that can be stopped: being prepared, starting or in progress.
    var activeRunId: String?
    var lastError: String?
    var lastErrorClass: String?
    var latestVisibleMessage: Message?
    var lastVisitedAt: String?
    var pendingRuntimeRequest: PendingRequest?
    var pendingBackgroundTasks: [BackgroundTask]?
    var lineage: Lineage
    var settledOverride: String?
    var snoozedUntil: String?
    var updatedAt: String
    var archivedAt: String?
    var deletedAt: String?
}

/// The runs of a thread, to know which one can be stopped.
struct T3Runs: Decodable, Sendable {
    struct Run: Decodable, Sendable {
        var id: String
        var ordinal: Int
        var status: String
    }
    struct Item: Decodable, Sendable {
        var type: String
        var runId: String?
        var status: String?
    }

    var runs: [Run]
    /// Only if asked for: in a long thread there are many.
    var turnItems: [Item]?

    /// The same one that T3 indicates as `activeRunId`.
    var activeId: String? {
        runs.filter { ["preparing", "starting", "running"].contains($0.status) }.max { $0.ordinal < $1.ordinal }?.id
    }

    /// T3 has recorded the request to stop it.
    func isStopRequested(for runId: String) -> Bool {
        turnItems?.contains { $0.type == "run_interrupt_request" && $0.runId == runId && $0.status != "cancelled" }
            == true
    }
}

/// The parts of a thread needed to show its requests.
struct T3Requests: Decodable, Sendable {
    struct Request: Decodable, Sendable {
        struct Capability: Decodable, Sendable {
            /// `live`: the agent waits for the answer during the turn; `message`: the answer starts a new
            /// one; `not_resumable`: it can no longer be answered.
            var type: String
        }

        var id: String
        var kind: String
        var status: String
        var createdAt: String
        var responseCapability: Capability?

        var isPending: Bool { status == "pending" && T3Thread.isUserRequest(kind) }
        var isQuestion: Bool { kind == "user_input" }
    }

    struct Item: Codable, Sendable {
        struct Option: Codable, Sendable {
            var decision: String
            var label: String?
            var warning: String?
            /// `project`: it applies to the whole project, and choosing it takes one more permission.
            var scope: String?
        }
        struct Question: Codable, Sendable {
            struct Option: Codable, Sendable {
                var label: String
                var description: String?
                /// What must be sent as the answer; if missing, the `label`.
                var value: String?
            }
            var id: String
            var header: String
            var question: String
            var options: [Option]
            var multiSelect: Bool?
            var minSelections: Int?
            var allowCustomAnswer: Bool?
        }

        var type: String
        var requestId: String?
        var prompt: String?
        var reason: String?
        var options: [Option]?
        var questions: [Question]?

        var isRequest: Bool { type == "approval_request" || type == "user_input_request" }

        private enum CodingKeys: CodingKey { case type, requestId, prompt, reason, options, questions }

        /// The other types of item can use the same names with other contents.
        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            type = try values.decode(String.self, forKey: .type)
            guard isRequest else { return }
            requestId = try values.decodeIfPresent(String.self, forKey: .requestId)
            prompt = try values.decodeIfPresent(String.self, forKey: .prompt)
            reason = try values.decodeIfPresent(String.self, forKey: .reason)
            options = try values.decodeIfPresent([Option].self, forKey: .options)
            questions = try values.decodeIfPresent([Question].self, forKey: .questions)
        }
    }

    var runtimeRequests: [Request]
    var turnItems: [Item]

    /// The item of the thread that contains the text and options of a request.
    func item(for request: Request) -> Item? {
        turnItems.last {
            $0.requestId == request.id
                && $0.type == (request.isQuestion ? "user_input_request" : "approval_request")
        }
    }
}

/// An update from `orchestration.subscribeShell`.
enum T3ShellItem: Decodable, Sendable {
    case snapshot(projects: [T3Project], threads: [T3Thread])
    /// A partial list: it updates the projects and carries no threads.
    case partialSnapshot(projects: [T3Project])
    case projectUpdated(T3Project)
    case projectRemoved(id: String)
    case threadUpdated(T3Thread, isActive: Bool)
    case threadRemoved(id: String)
    /// `synchronized`, `cursor` and whatever T3 will add.
    case other

    private struct Snapshot: Decodable {
        var projects: [T3Project]
        var threads: [T3Thread]
    }
    private struct Partial: Decodable { var projects: [T3Project] }
    private enum CodingKeys: CodingKey {
        case kind, snapshot, resolvedRepositoryIdentityRoots, project, projectId, location, thread, threadId
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        switch try values.decode(String.self, forKey: .kind) {
        case "snapshot":
            // What counts is that the field is there, not what it contains.
            if values.contains(.resolvedRepositoryIdentityRoots) {
                self = .partialSnapshot(projects: try values.decode(Partial.self, forKey: .snapshot).projects)
            } else {
                let snapshot = try values.decode(Snapshot.self, forKey: .snapshot)
                self = .snapshot(projects: snapshot.projects, threads: snapshot.threads)
            }
        case "project.updated":
            self = .projectUpdated(try values.decode(T3Project.self, forKey: .project))
        case "project.removed":
            self = .projectRemoved(id: try values.decode(String.self, forKey: .projectId))
        case "thread.updated":
            self = .threadUpdated(
                try values.decode(T3Thread.self, forKey: .thread),
                isActive: try values.decode(String.self, forKey: .location) == "active")
        case "thread.removed":
            self = .threadRemoved(id: try values.decode(String.self, forKey: .threadId))
        default:
            self = .other
        }
    }
}
