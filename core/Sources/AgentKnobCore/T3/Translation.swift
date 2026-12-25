import Foundation
import OrderedCollections

/// Translation from T3's state to the knob protocol. Only pure functions.
///
/// The status rules follow packages/client-runtime/src/state/{threadStatus,threadShell}.ts of T3
/// (v0.1.17).
enum Translation {
    private static let liveStatuses: Set = ["preparing", "queued", "starting", "running", "waiting"]

    /// The options T3 shows when the agent doesn't specify any of its own.
    private static let defaultOptions = ["accept", "acceptForSession", "decline", "cancel"]
        .map { ApprovalOption(decision: $0) }

    /// The state to show.
    ///
    /// - Parameters:
    ///   - details: the requests read from T3, by thread. A thread that is waiting but doesn't have
    ///     the details yet already appears as `waiting`.
    ///   - now: epoch milliseconds.
    ///   - home: home folder, to be shortened in paths.
    ///   - stopping: by thread, a run that can no longer be stopped.
    static func translate(
        threads: OrderedDictionary<String, T3Thread>, projects: [String: T3Project],
        details: [String: T3Requests], now: Double, home: String = "",
        stopping: [String: String] = [:]
    ) -> (threads: [ThreadSummary], waiting: [WaitingItem]) {
        var waiting: OrderedDictionary<String, WaitingItem> = [:]
        var waitingThreads: Set<String> = []

        for thread in threads.values where thread.deletedAt == nil && thread.archivedAt == nil {
            if thread.pendingBackgroundTasks?.contains(where: { $0.needsUserAction == true }) == true {
                waitingThreads.insert(listedAncestor(of: thread, in: threads).id)
            }
            guard thread.hasPendingRequest else { continue }
            let shownId = listedAncestor(of: thread, in: threads).id
            waitingThreads.insert(shownId)
            guard let requests = details[thread.id] else { continue }
            for request in requests.runtimeRequests where request.isPending {
                waiting[request.id] = waitingItem(
                    for: request, requests.item(for: request), threadId: shownId, home: home)
            }
        }

        var shown: [(summary: ThreadSummary, updatedAt: Double)] = []
        for thread in threads.values where thread.deletedAt == nil && thread.archivedAt == nil {
            let waits = waitingThreads.contains(thread.id)
            if !waits {
                let isSnoozed = thread.snoozedUntil.map { ISODate.milliseconds($0) > now } ?? false
                if !thread.isListed || thread.settledOverride == "settled" || isSnoozed { continue }
            }
            let run = waits ? (status: ThreadStatus.waiting, unread: false) : runStatus(of: thread)
            var summary = summary(
                of: thread, project: projects[thread.projectId]?.title ?? "", status: run.status,
                unread: run.unread)
            if run.status == .running, let runId = stoppableRun(of: thread, stopping: stopping) {
                summary.stopId = stopId(of: runId)
            }
            shown.append((summary, ISODate.milliseconds(thread.updatedAt)))
        }
        shown.sort { left, right in
            if left.summary.rank != right.summary.rank { return left.summary.rank < right.summary.rank }
            if left.updatedAt > right.updatedAt { return true }
            if left.updatedAt < right.updatedAt { return false }
            return left.summary.id < right.summary.id
        }
        let summaries = shown.prefix(KnobProtocol.Limits.threads).map(\.summary)
        let shownIds = Set(summaries.map(\.id))
        // Swift's sort keeps the order of equal elements.
        let items = waiting.values.filter { shownIds.contains($0.threadId) }
            .sorted { $0.askedAt < $1.askedAt }
            .prefix(KnobProtocol.Limits.waiting)
        return (summaries, Array(items))
    }

    /// "claudeAgent", "claude_work" → "claude"; "codex_personal" → "codex".
    static func providerName(_ instanceId: String) -> String {
        let scalars = instanceId.unicodeScalars
        if String(scalars.prefix(6)).lowercased() == "claude" { return "claude" }
        return Texts.short(String(scalars.prefix { $0 != "_" && $0 != "-" }))
    }

    // MARK: Threads

    /// The run in progress, if it hasn't already been asked to stop.
    static func stoppableRun(of thread: T3Thread, stopping: [String: String]) -> String? {
        stopping[thread.id] == thread.activeRunId ? nil : thread.activeRunId
    }

    /// How the knob knows a run: T3's id can exceed the limit of the protocol.
    static func stopId(of runId: String) -> String { Fingerprint.of(runId) }

    private static func summary(
        of thread: T3Thread, project: String, status: ThreadStatus, unread: Bool
    ) -> ThreadSummary {
        let startedAt = thread.latestRunStartedAt
        let completedAt = thread.latestRunCompletedAt
        var summary = ThreadSummary(
            id: thread.id, project: Texts.short(project), title: Texts.short(title(of: thread)),
            provider: providerName(thread.providerInstanceId), status: status, unread: unread ? true : nil)
        let since =
            switch status {
            case .waiting: thread.pendingRuntimeRequest?.createdAt
            case .running: thread.activityRunStartedAt ?? startedAt
            default: completedAt
            }
        summary.since = since.nonEmpty
        switch status {
        case .error:
            summary.statusDetail = thread.lastError.nonEmpty.map(Texts.short)
        case .done:
            if let message = thread.latestVisibleMessage, message.role == "assistant",
                !Texts.trim(message.text).isEmpty
            {
                summary.lastMessage = Texts.short(message.text)
            }
            if let startedAt, let completedAt {
                let duration = ISODate.milliseconds(completedAt) - ISODate.milliseconds(startedAt)
                // An invalid date gives NaN, which doesn't pass the comparison.
                if duration >= 0 { summary.durationMs = Int(duration) }
            }
        default:
            break
        }
        return summary
    }

    /// Subagents are called "Subagent: …".
    private static func title(of thread: T3Thread) -> String {
        let prefix = "subagent:"
        let start = String(thread.title.unicodeScalars.prefix(prefix.count))
        guard start.lowercased() == prefix else { return thread.title }
        return Texts.dropping(start, from: thread.title) ?? thread.title
    }

    private static func runStatus(of thread: T3Thread) -> (status: ThreadStatus, unread: Bool) {
        let visitedAt = thread.lastVisitedAt.nonEmpty.map(ISODate.milliseconds)
        let completedAt = thread.latestRunCompletedAt.nonEmpty.map(ISODate.milliseconds)
        if thread.activityRunStatus != nil || liveStatuses.contains(thread.status) { return (.running, false) }
        if thread.status == "failed" {
            let seen = if let visitedAt, let completedAt { completedAt <= visitedAt } else { false }
            // An error already seen is no longer an error, except for a usage limit that has been reached.
            return (thread.lastErrorClass == "usage_limit" || !seen ? .error : .idle, false)
        }
        guard thread.status != "interrupted", thread.status != "cancelled", let completedAt else {
            return (.idle, false)
        }
        // As in T3, without a recorded visit it can't be said to be "to be looked at".
        guard let visitedAt else { return (.done, false) }
        return (.done, completedAt > visitedAt && thread.latestRunQuiet != true)
    }

    /// The thread in the list that a subagent or a side chat belongs to.
    static func listedAncestor(
        of thread: T3Thread, in threads: OrderedDictionary<String, T3Thread>
    ) -> T3Thread {
        var current = thread
        var seen: Set<String> = []
        while !current.isListed, let parentId = current.lineage.parentThreadId,
            seen.insert(current.id).inserted, let parent = threads[parentId]
        {
            current = parent
        }
        return current
    }

    // MARK: Requests

    /// A request as the knob sees it. It has `revision` only if it can be answered.
    static func waitingItem(
        for request: T3Requests.Request, _ source: T3Requests.Item?, threadId: String, home: String
    ) -> WaitingItem {
        let isAnswerable = isAnswerable(request, source)
        var item =
            request.isQuestion
            ? question(request, source, threadId: threadId, isAnswerable: isAnswerable)
            : approval(request, source, threadId: threadId, home: home, isAnswerable: isAnswerable)
        if isAnswerable {
            // When read-only, only the long texts count; to answer, everything that is visible does.
            if isAnyTextCut(in: source) { item.truncated = true }
            item.revision = Fingerprint.of(item, from: source)
            item.readOnly = item.revision == nil ? true : nil
        }
        return item
    }

    private static func isAnyTextCut(in item: T3Requests.Item?) -> Bool {
        guard let item else { return false }
        var texts = (item.options ?? []).flatMap { [$0.label, $0.warning].compactMap(\.self) }
        for question in item.questions ?? [] {
            texts.append(question.header)
            texts += question.options.flatMap { [$0.label, $0.description].compactMap(\.self) }
        }
        return texts.contains(where: Texts.isShortCut)
            || Texts.clip(Texts.trim(item.reason ?? ""), to: KnobProtocol.Limits.longText).isCut
    }

    /// true if it can be answered from the knob in full and without ambiguity.
    private static func isAnswerable(_ request: T3Requests.Request, _ item: T3Requests.Item?) -> Bool {
        guard let item, let capability = request.responseCapability?.type else { return false }
        guard request.isQuestion else {
            // What can't be read isn't approved.
            return capability == "live" && !Texts.trim(item.prompt ?? "").isEmpty
                && !answerableOptions(of: item).isEmpty
        }
        let questions = item.questions ?? []
        return ["live", "message"].contains(capability)
            && (1...KnobProtocol.Limits.questions).contains(questions.count)
            && Set(questions.map(\.id)).count == questions.count
            && !questions.contains { $0.id.contains("\u{FFFD}") }
            && questions.allSatisfy { question in
                let shown = question.options.prefix(KnobProtocol.Limits.options)
                let needed = question.multiSelect == true ? question.minSelections ?? 1 : 1
                return needed <= shown.count
                    // The knob answers with the label: two equal ones can't be told apart.
                    && Set(shown.map { Texts.short($0.label) }).count == shown.count
                    // An emoji cut in half can't be sent back as it was.
                    && !shown.contains { $0.answer.contains("\u{FFFD}") }
            }
    }

    /// The options that the permission to answer allows. Those that apply to the whole project also
    /// require being able to change T3's settings: they stay on the computer.
    private static func answerableOptions(of item: T3Requests.Item) -> [T3Requests.Item.Option] {
        (item.options ?? defaultOptions.map { .init(decision: $0.decision) }).filter { $0.scope != "project" }
    }

    /// The knob's answers with the ids and values that T3 expects; nil if one doesn't match.
    static func values(
        of answers: [String: KnobAnswer.Selection], for questions: [T3Requests.Item.Question]
    ) -> [String: KnobAnswer.Selection]? {
        var values: [String: KnobAnswer.Selection] = [:]
        for (index, question) in questions.enumerated() {
            func value(_ label: String) -> String? {
                question.options.prefix(KnobProtocol.Limits.options).first { Texts.short($0.label) == label }?.answer
            }
            switch answers[shortId(ofQuestionAt: index)] {
            case .one(let label):
                guard let value = value(label) else { return nil }
                values[question.id] = .one(value)
            case .many(let labels):
                let chosen = labels.compactMap(value)
                guard chosen.count == labels.count else { return nil }
                values[question.id] = .many(chosen)
            case nil:
                return nil
            }
        }
        return values
    }

    private static func approval(
        _ request: T3Requests.Request, _ item: T3Requests.Item?, threadId: String, home: String,
        isAnswerable: Bool
    ) -> WaitingItem {
        let original = Texts.trim(item?.prompt ?? "")
        let prompt = request.kind.hasPrefix("file-") ? Texts.withTilde(original, home: home) : original
        let detail = Texts.clip(prompt, to: KnobProtocol.Limits.longText)
        let reason = Texts.trim(item?.reason ?? "")
        let options =
            (isAnswerable ? item.map(answerableOptions) : item?.options)?.map {
                ApprovalOption(
                    label: $0.label.nonEmpty.map(Texts.short), decision: $0.decision,
                    warning: $0.warning.nonEmpty.map(Texts.short))
            } ?? defaultOptions
        let firstLine = String(prompt.unicodeScalars.prefix { $0 != "\n" })
        return .approval(
            requestId: request.id, threadId: threadId, createdAt: request.createdAt, kind: request.kind,
            summary: Texts.short(firstLine),
            detail: detail.text.isEmpty ? nil : detail.text,
            reason: reason.isEmpty ? nil : Texts.clip(reason, to: KnobProtocol.Limits.longText).text,
            options: Array(options.prefix(KnobProtocol.Limits.options)),
            readOnly: true,
            truncated: detail.isCut || options.count > KnobProtocol.Limits.options ? true : nil)
    }

    /// The id of a question towards the knob, if it can be answered. T3's can be the full text of
    /// the question: four long questions would exceed the limit of a message.
    private static func shortId(ofQuestionAt index: Int) -> String { "q\(index + 1)" }

    private static func question(
        _ request: T3Requests.Request, _ item: T3Requests.Item?, threadId: String, isAnswerable: Bool
    ) -> WaitingItem {
        let source = item?.questions ?? []
        let shown = source.prefix(KnobProtocol.Limits.questions)
        var isCut = source.count > shown.count
        let questions = shown.enumerated().map { index, question in
            let text = Texts.clip(question.question, to: KnobProtocol.Limits.longText)
            isCut = isCut || text.isCut || question.options.count > KnobProtocol.Limits.options
            return Question(
                id: isAnswerable ? shortId(ofQuestionAt: index) : question.id,
                header: Texts.short(question.header), question: text.text,
                options: question.options.prefix(KnobProtocol.Limits.options).map {
                    QuestionOption(
                        label: Texts.short($0.label), description: $0.description.nonEmpty.map(Texts.short))
                },
                multiSelect: question.multiSelect == true ? true : nil,
                minSelections: question.minSelections == 0 ? nil : question.minSelections,
                allowCustomAnswer: question.allowCustomAnswer == true ? true : nil)
        }
        return .question(
            requestId: request.id, threadId: threadId, createdAt: request.createdAt, questions: questions,
            readOnly: true, truncated: isCut ? true : nil)
    }
}

extension T3Requests.Item.Question.Option {
    /// Like T3's client: the exact value, if there is one, otherwise the label without surrounding spaces.
    var answer: String { value ?? Texts.trim(label) }
}

extension T3Thread {
    /// The requests the knob can show; T3 handles the renewal of accesses by itself.
    static func isUserRequest(_ kind: String) -> Bool {
        kind != "auth_refresh" && kind != "dynamic_tool_call"
    }

    /// It appears in T3's list: it isn't a subagent, a side chat or the step of another piece of work.
    var isListed: Bool {
        lineage.relationshipToParent != "subagent" && lineage.sideChat != true && lineage.workflowStep != true
    }

    /// true if the thread has a request whose details must be read.
    var hasPendingRequest: Bool {
        guard deletedAt == nil, archivedAt == nil, let pendingRuntimeRequest,
            Self.isUserRequest(pendingRuntimeRequest.kind)
        else { return false }
        // The provider's native subagents ask through the parent thread.
        return !(lineage.relationshipToParent == "subagent" && creationSource == "provider")
    }
}

extension String? {
    /// nil for an empty text too.
    fileprivate var nonEmpty: String? { self?.isEmpty == false ? self : nil }
}
