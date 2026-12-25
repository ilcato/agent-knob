import Foundation

/// A line of the answer log. Never the text of a command or of a question.
public struct AnswerRecord: Equatable, Sendable {
    /// nil if the request was already gone.
    public var source: String?
    /// The type of request: command, file-change… or question. `stop` for an agent to stop.
    public var kind: String
    /// The decision taken; nil for a question and for a stop.
    public var decision: String?
    public var outcome: AnswerOutcome

    public init(source: String?, kind: String, decision: String?, outcome: AnswerOutcome) {
        self.source = source
        self.kind = kind
        self.decision = decision
        self.outcome = outcome
    }
}

/// Receives the answers and the stops from the knobs, rechecks them, forwards them to the source and
/// reports their outcome.
/// The rules are in docs/protocol.md, "What the bridge must guarantee".
@BridgeActor
final class AnswerDesk: HubListener {
    /// The knob that answered.
    struct Knob {
        let send: @BridgeActor (_ isAccepted: Bool, _ code: KnobResult.Code?, _ origin: String?) -> Void
        let sendState: @BridgeActor () -> Void
    }

    private struct Pending {
        let command: KnobCommand
        var knobs: [Knob]
        /// The program it is addressed to; nil if the request was already gone.
        let program: SourceTraits?
        /// Prepared on arrival: by the time the outcome is known, the request may already be gone.
        var record: AnswerRecord
    }

    private let hub: Hub
    private let source: @BridgeActor (String) -> (any AnsweringSource)?
    private let onAnswer: @Sendable (AnswerRecord) -> Void
    private var pending: [KnobTarget: Pending] = [:]
    /// Accepted, but still in the state sent to the knob.
    private var accepted: Set<KnobTarget> = []

    init(
        hub: Hub, source: @escaping @BridgeActor (String) -> (any AnsweringSource)?,
        onAnswer: @escaping @Sendable (AnswerRecord) -> Void = { _ in }
    ) {
        self.hub = hub
        self.source = source
        self.onAnswer = onAnswer
        hub.listen(self)
    }

    func receive(_ command: KnobCommand, from knob: Knob) {
        let target = command.target
        let origin = hub.source(of: target)
        let request = Pending(
            command: command, knobs: [knob], program: origin?.program,
            record: record(of: command, from: origin?.program.id))
        // The program gets only one confirmation at a time for each request, or for each run to stop.
        if let current = pending[target] {
            if current.command == command {
                pending[target]?.knobs.append(knob)
            } else {
                report(.error, of: request)
            }
            return
        }
        guard !accepted.contains(target) else { return report(.resolved, of: request) }
        // It is still there but the knob no longer sees it, because the source dropped or there isn't room
        // for everything: it hasn't been resolved elsewhere.
        if let origin, !target.isShown(in: hub.state.threads, hub.state.waiting) {
            return report(origin.isOnline ? .changed : .offline, of: request)
        }
        if let problem = problem(with: command) { return report(problem, of: request) }
        // It is gone, but the state that says so is waiting for the outcome of another confirmation.
        guard let origin else { return report(.resolved, of: request) }
        guard let source = source(origin.program.id) else { return report(.readOnly, of: request) }
        if case .stop = command, !origin.program.canStop { return report(.readOnly, of: request) }
        // No queue: a confirmation delivered later might no longer be the one the user wanted.
        guard origin.isOnline else { return report(.offline, of: request) }

        pending[target] = request
        hub.answerStarted(target)
        Task {
            let outcome =
                switch command {
                case .answer(let answer): await source.respond(to: answer)
                case .stop(let stop): await source.stop(stop)
                }
            // If it has disappeared in the meantime it must not be remembered: T3 reuses the id of a run when
            // it retries it.
            if outcome == .accepted, target.isShown(in: hub.state.threads, hub.state.waiting) {
                accepted.insert(target)
            }
            // Other knobs may have joined in the meantime.
            guard let request = pending.removeValue(forKey: target) else { return }
            report(outcome, of: request) {
                hub.answerEnded(target)
                if outcome != .accepted { source.publishNow() }
            }
        }
    }

    private func item(for answer: KnobAnswer) -> WaitingItem? {
        hub.state.waiting.first { $0.requestId == answer.requestId }
    }

    private func problem(with command: KnobCommand) -> AnswerOutcome? {
        switch command {
        case .answer(let answer): item(for: answer).map { Self.problem(with: answer, to: $0) } ?? .resolved
        case .stop(let stop): Self.problem(with: stop, in: hub.state.threads)
        }
    }

    /// Why the agent can't be stopped; nil if it is fine.
    nonisolated static func problem(with stop: KnobStop, in threads: [ThreadSummary]) -> AnswerOutcome? {
        guard let thread = threads.first(where: { $0.id == stop.threadId }) else { return .resolved }
        switch thread.status {
        case .running:
            guard let stopId = thread.stopId else { return .readOnly }
            return stopId == stop.stopId ? nil : .changed
        // It hasn't finished: it stopped to ask you something.
        case .waiting: return .changed
        case .idle, .done, .error: return .resolved
        }
    }

    /// Why the answer can't be forwarded; nil if it is fine. The knob already does these checks, but
    /// between its gesture and the arrival of the message the request may have changed.
    nonisolated static func problem(with answer: KnobAnswer, to item: WaitingItem) -> AnswerOutcome? {
        guard item.readOnly != true, let revision = item.revision else { return .readOnly }
        guard revision == answer.revision else { return .changed }
        guard item.threadId == answer.threadId else { return .error }
        switch (item.type, answer.choice) {
        case (.approval, .decision(let decision)):
            guard item.options?.contains(where: { $0.decision == decision }) == true else { return .error }
            // If the text is truncated, not everything has been read: it can only be declined. This
            // applies to every type of request, because the others can contain commands too: this is how
            // T3 asks to run a repository's hooks.
            let isRefusal = decision == "decline" || decision == "cancel"
            return item.truncated == true && !isRefusal ? .readOnly : nil
        case (.question, .answers(let answers)):
            let questions = item.questions ?? []
            let isComplete =
                !questions.isEmpty && answers.count == questions.count
                && questions.allSatisfy { isValid(answers[$0.id], for: $0) }
            return isComplete ? nil : .error
        default:
            return .error
        }
    }

    private nonisolated static func isValid(_ selection: KnobAnswer.Selection?, for question: Question) -> Bool {
        let labels = question.options.map(\.label)
        switch selection {
        case .one(let label):
            return question.multiSelect != true && labels.contains(label)
        case .many(let chosen):
            return question.multiSelect == true && Set(chosen).count == chosen.count
                && chosen.count >= question.minimumSelections && chosen.allSatisfy(labels.contains)
        case nil:
            return false
        }
    }

    /// First the outcome, then the state that follows from it.
    private func report(
        _ outcome: AnswerOutcome, of request: Pending, then update: @BridgeActor () -> Void = {}
    ) {
        var record = request.record
        record.outcome = outcome
        onAnswer(record)
        let code: KnobResult.Code? =
            switch outcome {
            case .accepted, .unconfirmed: nil
            case .resolved: .resolved
            case .changed: .changed
            case .readOnly: .readOnly
            case .offline: .offline
            case .error: .error
            }
        let origin = code == .offline ? request.program?.shortName : nil
        if outcome != .unconfirmed { for knob in request.knobs { knob.send(outcome == .accepted, code, origin) } }
        update()
        if outcome == .resolved || outcome == .changed { for knob in request.knobs { knob.sendState() } }
    }

    private func record(of command: KnobCommand, from source: String?) -> AnswerRecord {
        guard case .answer(let answer) = command else {
            return AnswerRecord(source: source, kind: "stop", decision: nil, outcome: .unconfirmed)
        }
        let decision: String? = if case .decision(let decision) = answer.choice { decision } else { nil }
        return AnswerRecord(
            source: source,
            // If the request is gone, the type of answer still says something.
            kind: item(for: answer)?.kind ?? (decision == nil ? "question" : "approval"),
            decision: decision.map { Self.decisions.contains($0) ? $0 : "?" }, outcome: .unconfirmed)
    }

    /// The only ones that end up in the log as they are: the others were written by whoever sent the message.
    private static let decisions: Set = ["accept", "acceptForSession", "acceptAlways", "decline", "cancel"]

    func stateChanged(_ state: KnobState) {
        accepted = accepted.filter { $0.isShown(in: state.threads, state.waiting) }
    }

    func alert(_ alert: KnobAlert) -> Bool { false }
}

extension KnobCommand {
    var target: KnobTarget {
        switch self {
        case .answer(let answer): .request(answer.requestId)
        case .stop(let stop): .work(threadId: stop.threadId, stopId: stop.stopId)
        }
    }
}

extension Question {
    /// How many options must be chosen at least.
    var minimumSelections: Int { multiSelect == true ? max(1, minSelections ?? 1) : 1 }
}
