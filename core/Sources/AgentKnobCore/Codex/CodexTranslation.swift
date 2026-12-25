import Foundation
import OrderedCollections

/// Translation from Codex's state to the knob's protocol. Pure functions only.
enum CodexTranslation {
    /// Codex's ids must not be confused with those of another program.
    private static let prefix = "codex:"

    static func threadId(of id: String) -> String { prefix + id }

    /// The number of a request starts over when the service restarts.
    static func requestId(of ask: CodexAsk) -> String { "\(prefix)\(ask.threadId):\(ask.id.description)" }

    /// The run in progress, as the knob knows it.
    static func stopId(of turnId: String) -> String { Fingerprint.of(turnId) }

    /// - Parameters:
    ///   - unread: the sessions with something to look at.
    ///   - asks: what the agents are asking.
    ///   - stopping: per session, a run that has already been asked to stop.
    static func translate(
        threads: [String: CodexThread], turns: [String: CodexTurn], unread: Set<String>,
        asks: some Collection<CodexAsk>, stopping: [String: String] = [:], home: String = ""
    ) -> (threads: [ThreadSummary], waiting: [WaitingItem]) {
        let asked = asks.filter { threads[$0.threadId] != nil }.sorted { $0.askedAt < $1.askedAt }
        // A waiting subagent is shown in the session that started it.
        var waitingSince: [String: Double?] = [:]
        for thread in threads.values where thread.status == .active(waits: true) {
            let id = listedAncestor(of: thread, in: threads).id
            let since = asked.first { $0.threadId == thread.id }?.details.startedAtMs
            waitingSince[id] = [waitingSince[id] ?? nil, since].compactMap(\.self).min()
        }
        let shown: [(summary: ThreadSummary, updatedAt: Double)] = threads.values.compactMap { thread in
            guard isListed(thread, in: threads), isWorthShowing(thread) else { return nil }
            var summary = summary(
                of: thread, lastTurn: turns[thread.id], isUnread: unread.contains(thread.id),
                stopping: stopping[thread.id], home: home)
            if let since = waitingSince[thread.id] {
                summary = ThreadSummary(
                    id: summary.id, project: summary.project, title: summary.title, provider: summary.provider,
                    status: .waiting, since: since.map(ISODate.text))
            }
            return (summary, thread.updatedAt ?? 0)
        }
        let summaries = shown.sorted {
            ($0.summary.rank, -$0.updatedAt, $0.summary.id) < ($1.summary.rank, -$1.updatedAt, $1.summary.id)
        }.prefix(KnobProtocol.Limits.threads).map(\.summary)
        let shownIds = Set(summaries.map(\.id))
        let waiting = asked.compactMap { ask in
            threads[ask.threadId].map { waitingItem(for: ask, in: listedAncestor(of: $0, in: threads), home: home) }
        }.filter { shownIds.contains($0.threadId) }.prefix(KnobProtocol.Limits.waiting)
        return (summaries, Array(waiting))
    }

    // MARK: Sessions

    /// A subagent is not listed, if the session that started it is there.
    private static func isListed(_ thread: CodexThread, in threads: [String: CodexThread]) -> Bool {
        listedAncestor(of: thread, in: threads).id == thread.id
    }

    /// Just opened, `codex` already has an empty session: until something is written to it there is nothing to show.
    private static func isWorthShowing(_ thread: CodexThread) -> Bool {
        if case .active = thread.status { return true }
        return !title(of: thread).isEmpty
    }

    static func listedAncestor(of thread: CodexThread, in threads: [String: CodexThread]) -> CodexThread {
        var current = thread
        var seen: Set<String> = []
        while let parentId = current.parentThreadId, seen.insert(current.id).inserted, let parent = threads[parentId] {
            current = parent
        }
        return current
    }

    private static func title(of thread: CodexThread) -> String {
        [thread.name, thread.preview].compactMap { $0.map(Texts.short) }.first { !$0.isEmpty } ?? ""
    }

    private static func summary(
        of thread: CodexThread, lastTurn turn: CodexTurn?, isUnread: Bool, stopping: String?, home: String
    ) -> ThreadSummary {
        func summary(_ status: ThreadStatus, since: Double? = nil) -> ThreadSummary {
            ThreadSummary(
                id: threadId(of: thread.id), project: Texts.folder(thread.cwd ?? "", home: home),
                title: title(of: thread), provider: "codex", status: status,
                since: since.map { ISODate.text($0 * 1000) })
        }
        switch thread.status {
        case .active(waits: true):
            return summary(.waiting)
        case .active(waits: false):
            guard let turn, turn.isRunning else { return summary(.running) }
            var running = summary(.running, since: turn.startedAt)
            if turn.id != stopping { running.stopId = stopId(of: turn.id) }
            return running
        case .systemError:
            return failed(summary(.error, since: turn?.completedAt), turn)
        case .idle, .notLoaded, .unknown:
            switch turn?.status {
            // As for T3: an error already seen is no longer an error.
            case "failed": return isUnread ? failed(summary(.error, since: turn?.completedAt), turn) : summary(.idle)
            case "completed":
                var done = summary(.done, since: turn?.completedAt)
                done.unread = isUnread ? true : nil
                let message = turn?.items?.last { $0.type == "agentMessage" }?.text.map(Texts.short)
                done.lastMessage = message?.isEmpty == false ? message : nil
                if let duration = turn?.durationMs, duration >= 0 { done.durationMs = Int(duration) }
                return done
            default: return summary(.idle, since: turn?.completedAt)
            }
        }
    }

    private static func failed(_ summary: ThreadSummary, _ turn: CodexTurn?) -> ThreadSummary {
        var summary = summary
        let message = turn?.error?.message.map(Texts.short)
        summary.statusDetail = message?.isEmpty == false ? message : nil
        return summary
    }

    // MARK: Requests

    /// A request as the knob sees it. It has `revision` only if it can be answered.
    ///
    /// - Parameter thread: the session it is shown in.
    static func waitingItem(for ask: CodexAsk, in thread: CodexThread, home: String) -> WaitingItem {
        var item =
            ask.kind == .question
            ? question(ask, in: thread.id) : approval(ask, in: thread, home: home)
        let isAnswerable = isAnswerable(ask) && item.options?.isEmpty != true
        item.readOnly = true
        if isAnswerable {
            item.revision = Fingerprint.of(item, from: ask)
            item.readOnly = item.revision == nil ? true : nil
        }
        return item
    }

    /// true if it can be answered from the knob knowing everything that is being granted. When in doubt, no.
    private static func isAnswerable(_ ask: CodexAsk) -> Bool {
        let details = ask.details
        switch ask.kind {
        case .command:
            return details.kind ?? "command" == "command" && !Texts.trim(details.command ?? "").isEmpty
                && details.cwd != nil && details.networkApprovalContext == nil && details.additionalPermissions == nil
                // On another machine the same command does something else.
                && [nil, "local"].contains(details.environmentId)
        case .fileChange:
            return ask.changes?.isEmpty == false && details.grantRoot == nil
        case .question:
            let questions = details.questions ?? []
            return (1...KnobProtocol.Limits.questions).contains(questions.count)
                && Set(questions.map(\.id)).count == questions.count
                && questions.allSatisfy { question in
                    let shown = (question.options ?? []).prefix(KnobProtocol.Limits.options)
                    // The knob answers with the label: two equal ones can't be told apart.
                    return !shown.isEmpty && Set(shown.map { Texts.short($0.label) }).count == shown.count
                        && question.isSecret != true && !question.id.contains("\u{FFFD}")
                        && !shown.contains { $0.label.contains("\u{FFFD}") }
                }
        case .permission, .elicitation:
            return false
        }
    }

    private static func approval(_ ask: CodexAsk, in thread: CodexThread, home: String) -> WaitingItem {
        let details = ask.details
        let command = Texts.script(of: Texts.trim(details.command ?? ""))
        let (kind, text): (String, String) =
            switch ask.kind {
            case .command:
                ("command", Texts.command(command, in: details.cwd == thread.cwd ? nil : details.cwd, home: home))
            case .fileChange: ("file-change", describe(ask.changes ?? [], home: home))
            case .elicitation: ("mcp-elicitation", Texts.trim(details.message ?? ""))
            case .permission, .question: ("permission", "")
            }
        let detail = Texts.clip(text, to: KnobProtocol.Limits.longText)
        let reason = Texts.clip(Texts.trim(details.reason ?? ""), to: KnobProtocol.Limits.longText)
        let summary =
            ask.kind == .fileChange
            ? (ask.changes ?? []).map { Texts.oneLine(Texts.withTilde($0.path, home: home)) }.joined(separator: ", ")
            : String((ask.kind == .command ? command : text).unicodeScalars.prefix { $0 != "\n" })
        return .approval(
            requestId: requestId(of: ask), threadId: threadId(of: thread.id),
            createdAt: details.startedAtMs.map(ISODate.text), kind: kind, summary: Texts.short(summary),
            detail: detail.text.isEmpty ? nil : detail.text, reason: reason.text.isEmpty ? nil : reason.text,
            options: decisions(for: ask).map { $0.option }, truncated: detail.isCut || reason.isCut ? true : nil)
    }

    /// The decisions that can be made from the knob, in Codex's order.
    static func decisions(for ask: CodexAsk) -> [(option: ApprovalOption, decision: CodexDecision)] {
        let available: [CodexDecision] =
            switch ask.kind {
            case .command: ask.details.availableDecisions ?? []
            // For a file change Codex does not list them: they are the ones its terminal shows.
            case .fileChange: [.accept, .acceptForSession, .cancel]
            default: []
            }
        var names: Set<String> = []
        return available.compactMap { decision in
            guard decision != .other, names.count < KnobProtocol.Limits.options, names.insert(decision.name).inserted
            else { return nil }
            guard case .acceptAlways(let prefix) = decision else {
                return (ApprovalOption(decision: decision.name), decision)
            }
            // What is being approved from here on must be said. If it can't be read in full, it stays on the computer.
            let rule = Texts.visible(Texts.shellCommand(prefix))
            guard !prefix.isEmpty, Texts.short(rule) == rule else { return nil }
            return (ApprovalOption(decision: decision.name, warning: rule), decision)
        }
    }

    /// Each file with its changes. Without words, which would need translating: `+` is a new file, `-` a removed
    /// one, `→` a moved one.
    private static func describe(_ changes: [CodexChange], home: String) -> String {
        changes.map { change in
            // A name with a line break in it would look like a line of the changes.
            func name(_ path: String) -> String { Texts.oneLine(Texts.withTilde(path, home: home)) }
            let path = name(change.path)
            func marked(_ sign: String) -> String {
                var lines = change.diff.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false)
                if lines.last?.isEmpty == true { lines.removeLast() }
                return (["\(sign) \(path)"] + lines.map { sign + String($0) }).joined(separator: "\n")
            }
            switch change.kind.type {
            case "add": return marked("+")
            case "delete": return marked("-")
            default:
                let target = change.kind.movePath.map { " → \(name($0))" } ?? ""
                return "\(path)\(target)\n\(change.diff)"
            }
        }.joined(separator: "\n\n")
    }

    // MARK: Questions

    private static func shortId(ofQuestionAt index: Int) -> String { "q\(index + 1)" }

    private static func question(_ ask: CodexAsk, in threadId: String) -> WaitingItem {
        let source = ask.details.questions ?? []
        let shown = source.prefix(KnobProtocol.Limits.questions)
        var isCut = source.count > shown.count
        /// A short text; if it is truncated, the request says so.
        func short(_ text: String) -> String {
            isCut = isCut || Texts.isShortCut(text)
            return Texts.short(text)
        }
        let questions = shown.enumerated().map { index, question in
            let text = Texts.clip(question.question, to: KnobProtocol.Limits.longText)
            let options = question.options ?? []
            isCut = isCut || text.isCut || options.count > KnobProtocol.Limits.options
            return Question(
                id: shortId(ofQuestionAt: index), header: short(question.header ?? ""), question: text.text,
                options: options.prefix(KnobProtocol.Limits.options).map { option in
                    let description = option.description.map(short)
                    return QuestionOption(
                        label: short(option.label), description: description?.isEmpty == false ? description : nil)
                },
                allowCustomAnswer: question.isOther == true ? true : nil)
        }
        return .question(
            requestId: requestId(of: ask), threadId: self.threadId(of: threadId),
            createdAt: ask.details.startedAtMs.map(ISODate.text), questions: questions, truncated: isCut ? true : nil)
    }

    /// The knob's answers with Codex's ids and labels; nil if one does not match.
    static func values(of answers: [String: KnobAnswer.Selection], for ask: CodexAsk) -> [String: [String]]? {
        var values: [String: [String]] = [:]
        for (index, question) in (ask.details.questions ?? []).enumerated() {
            guard case .one(let label) = answers[shortId(ofQuestionAt: index)],
                let option = question.options?.prefix(KnobProtocol.Limits.options)
                    .first(where: { Texts.short($0.label) == label })
            else { return nil }
            values[question.id] = [option.label]
        }
        return values
    }
}

extension CodexAsk {
    /// To sort them from the oldest.
    fileprivate var askedAt: Double { details.startedAtMs ?? .infinity }
}
