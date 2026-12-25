import Foundation
import OrderedCollections

@BridgeActor
protocol HubListener: AnyObject {
    func stateChanged(_ state: KnobState)
    /// Returns true if at least one knob received the alert.
    func alert(_ alert: KnobAlert) -> Bool
}

/// Merges the states of the sources, tells the listeners when they change and derives the `alert` messages
/// from them.
@BridgeActor
final class Hub {
    /// A program and the last agents it sent.
    private struct Snapshot {
        let program: SourceTraits
        /// `connecting` until something is known about it.
        var state = SourceState.connecting
        var threads: [ThreadSummary] = []
        var waiting: [WaitingItem] = []
        /// Since when it has stopped responding, if it was responding until a moment ago.
        var droppedAt: ContinuousClock.Instant?

        var isLive: Bool { state == .online || state == .demo }
        /// It should respond, and it doesn't.
        var isMissed: Bool {
            switch state {
            case .offline, .incompatible, .revoked, .incomplete, .connecting: true
            case .online, .demo, .notRunning, .notConnected: false
            }
        }

        /// Waiting for it to come back isn't enough.
        var needsConnecting: Bool { state == .revoked || state == .incomplete }

        /// Without the program, its agents aren't there either. The ones it will find when it reopens are
        /// different, even if they have the same ids: a request of theirs must play a sound.
        mutating func forgetIfClosed() {
            if state == .notRunning, droppedAt == nil { (threads, waiting) = ([], []) }
        }

        /// What is shown next to the agents of another program: everything if it is responding, or if it
        /// may come back in a moment. For one that isn't responding, what is waiting for the user stays: if
        /// it disappeared it would look resolved, and the knob would forget what has already been seen or
        /// put off. To an answer the bridge says anyway that the program is off.
        var shown: Snapshot? {
            if isLive || droppedAt != nil { return self }
            guard state == .offline || state == .incompatible else { return nil }
            var rest = self
            // Without the agents whose activity is no longer known.
            rest.threads.removeAll { thread in
                switch thread.status {
                case .waiting, .error: false
                case .done: thread.unread != true
                case .running, .idle: true
                }
            }
            return rest.threads.isEmpty ? nil : rest
        }
    }

    private(set) var state: KnobState
    private var snapshots: OrderedDictionary<String, Snapshot>
    private var listeners: [any HubListener] = []
    /// Requests already announced to at least one knob.
    private var announced: Set<String> = []
    private var statuses: [String: ThreadStatus]?
    private let outcomeDelay: Duration
    /// What the confirmations whose outcome is awaited refer to.
    private var answering: Set<KnobTarget> = []
    /// The new state is waiting for the outcome of an answer.
    private var holding: Task<Void, Never>?
    private let holdLimit: Duration
    private let dropGrace: Duration

    /// Longer than the first four attempts to reconnect to T3 (`Retry`), which come within 15 seconds.
    static let defaultDropGrace = Duration.seconds(20)

    /// - Parameters:
    ///   - sources: the programs, in the order they go in when everything else is equal.
    ///   - dropGrace: how long the agents of a dropped source stay, if the others are responding. It is
    ///     the time to restart: if a request disappeared immediately, the knob would say that it was
    ///     resolved elsewhere.
    init(
        sources: [SourceTraits] = [], outcomeDelay: Duration = .seconds(3), holdLimit: Duration = .seconds(2),
        dropGrace: Duration = Hub.defaultDropGrace
    ) {
        snapshots = OrderedDictionary(uniqueKeysWithValues: sources.map { ($0.id, Snapshot(program: $0)) })
        state = Self.merge(Array(snapshots.values))
        self.dropGrace = dropGrace
        self.outcomeDelay = outcomeDelay
        self.holdLimit = holdLimit
    }

    func listen(_ listener: any HubListener) {
        listeners.append(listener)
    }

    func removeListeners() {
        listeners = []
    }

    /// A program has stopped responding, or the user has disconnected it. That it is responding is said by
    /// its data, with `update`: before that, the knob would see the old data as current.
    func setState(_ state: SourceState, of source: String) {
        var snapshot = snapshot(of: source)
        if state == .notConnected || state == .incomplete {
            // The user asked for it, or permissions are missing: nothing is shown halfway.
            snapshot = Snapshot(program: snapshot.program)
        } else if snapshot.isLive {
            let now = ContinuousClock.now
            snapshot.droppedAt = now
            Task { [weak self, dropGrace] in
                try? await Task.sleep(for: dropGrace)
                // It may have reconnected, or dropped again.
                guard let self, snapshots[source]?.droppedAt == now else { return }
                snapshots[source]?.droppedAt = nil
                snapshots[source]?.forgetIfClosed()
                refresh()
            }
        }
        snapshot.state = state
        snapshot.forgetIfClosed()
        snapshots[source] = snapshot
        refresh()
    }

    /// - Parameter state: `online`, or `demo`.
    func update(_ source: String, state: SourceState, threads: [ThreadSummary], waiting: [WaitingItem]) {
        var snapshot = snapshot(of: source)
        snapshot.state = state
        snapshot.threads = threads
        // The knob offers "Stop" only for agents that have a `stopId`.
        if !snapshot.program.canStop { for index in threads.indices { snapshot.threads[index].stopId = nil } }
        snapshot.waiting = waiting
        snapshot.droppedAt = nil
        snapshots[source] = snapshot
        refresh()
    }

    private func snapshot(of source: String) -> Snapshot {
        // For one that hasn't declared itself, nobody knows what it can't do.
        snapshots[source] ?? Snapshot(program: SourceTraits(id: source, name: source, isControllable: true))
    }

    /// Publishes the most recent state. If a request with an answer in progress disappears from it, or a
    /// run that is being stopped, it waits for the outcome: the knob must know how it went before seeing
    /// them disappear, otherwise it would say that it happened elsewhere.
    private func refresh(evenIfAnswering isForced: Bool = false) {
        let next = Self.merge(Array(snapshots.values))
        let isEarly = answering.contains {
            $0.isShown(in: state.threads, state.waiting) && !$0.isShown(in: next.threads, next.waiting)
        }
        if isEarly, !isForced {
            guard holding == nil else { return }
            holding = Task { [weak self, holdLimit] in
                // If the outcome is late, an old state is worse.
                try? await Task.sleep(for: holdLimit)
                if !Task.isCancelled { self?.refresh(evenIfAnswering: true) }
            }
            return
        }
        holding?.cancel()
        holding = nil
        publish(next)
        announceRequests()
        announceOutcomes()
    }

    /// The program of a request or of a run, and whether it is responding at this moment.
    func source(of target: KnobTarget) -> (program: SourceTraits, isOnline: Bool)? {
        snapshots.values.first { target.isShown(in: $0.threads, $0.waiting) }
            .map { ($0.program, $0.state == .online) }
    }

    /// A confirmation is in progress: the state in which what it refers to disappears waits for its outcome.
    func answerStarted(_ target: KnobTarget) {
        answering.insert(target)
    }

    /// The outcome has already been sent to the knob, or will never be known.
    func answerEnded(_ target: KnobTarget) {
        answering.remove(target)
        refresh()
    }

    /// A knob has just connected: the requests never announced play their sound now.
    func announcePending() {
        announceRequests()
    }

    private func publish(_ next: KnobState) {
        guard next != state else { return }
        state = next
        for listener in listeners { listener.stateChanged(next) }
    }

    /// Only what the user has connected counts. The programs that are responding are what matters; for
    /// those that aren't, what `Snapshot.shown` says stays.
    private static func merge(_ snapshots: [Snapshot]) -> KnobState {
        let connected = snapshots.filter { $0.state != .notConnected }
        guard !connected.isEmpty else { return KnobState(source: .unpaired, threads: [], waiting: []) }
        let live = connected.filter(\.isLive)
        let missed = connected.filter(\.isMissed)
        if live.allSatisfy(\.threads.isEmpty) {
            // "No agents" would be false: the knob says who is missing, and shows its last state. For one
            // that closed a moment ago it says so only if no other program is responding.
            let closing = connected.first { $0.droppedAt != nil && !$0.threads.isEmpty }
            if let absent = missed.first ?? (live.isEmpty ? closing : nil) {
                return state(
                    of: connected.filter { $0.isMissed || $0.droppedAt != nil },
                    source: absent.needsConnecting ? .unpaired : .offline, name: absent.program.name)
            }
        }
        return state(
            of: connected.compactMap(\.shown), source: live.contains { $0.state == .demo } ? .demo : .online)
    }

    /// The agents of those programs in a single list.
    private static func state(of shown: [Snapshot], source: SourceStatus, name: String? = nil) -> KnobState {
        let threads = interleave(
            shown.map { snapshot in
                // If only one program is visible there is nothing to tell apart.
                guard shown.count > 1 else { return snapshot }
                var snapshot = snapshot
                for index in snapshot.threads.indices { snapshot.threads[index].say(origin: snapshot.program.shortName) }
                return snapshot
            })
        let ids = Set(threads.map(\.id))
        // If there isn't room for all of them, the ones that can be answered stay.
        // Swift's sort keeps the order of equal elements.
        let waiting = shown.sorted { $0.program.isControllable && !$1.program.isControllable }
            .flatMap(\.waiting).filter { ids.contains($0.threadId) }.prefix(KnobProtocol.Limits.waiting)
            .sorted { $0.askedAt < $1.askedAt }
        return KnobState(source: source, sourceName: name, threads: threads, waiting: Array(waiting))
    }

    /// A single list, by importance. Every program keeps its own order; between two programs, the one that
    /// changed most recently comes first, and the one whose date is unknown comes last.
    private static func interleave(_ snapshots: [Snapshot]) -> [ThreadSummary] {
        var rest = snapshots.map { snapshot in
            snapshot.threads.sorted { $0.rank < $1.rank }
                .map { ($0, $0.since.flatMap(ISODate.parse) ?? -.infinity) }[...]
        }
        var merged: [ThreadSummary] = []
        while let next = rest.indices.filter({ !rest[$0].isEmpty }).min(by: { left, right in
                let ((left, leftSince), (right, rightSince)) = (rest[left].first!, rest[right].first!)
                return left.rank != right.rank ? left.rank < right.rank : leftSince > rightSince
            })
        {
            merged.append(rest[next].removeFirst().0)
        }
        // If there isn't room for everyone, the agents waiting for an answer that can be given from here stay
        // anyway.
        let limit = KnobProtocol.Limits.threads
        guard merged.count > limit else { return merged }
        let needed = snapshots.filter(\.program.isControllable).flatMap(\.threads).filter { $0.status == .waiting }
        let kept = Set(OrderedSet((needed + merged).map(\.id)).prefix(limit))
        return merged.filter { kept.contains($0.id) }
    }

    private func announceRequests() {
        // What isn't shown right now counts too: if the source comes back, it must not play a sound again.
        announced.formIntersection(snapshots.values.flatMap(\.waiting).map(\.requestId))
        for item in state.waiting where !announced.contains(item.requestId) {
            let alert = KnobAlert(
                kind: item.type == .approval ? .approval : .question,
                threadId: item.threadId, requestId: item.requestId)
            if deliver(alert) { announced.insert(item.requestId) }
        }
    }

    /// "Done" and "error" play a sound only for work seen in progress, not at the first reading.
    private func announceOutcomes() {
        let previous = statuses
        // Also of the agents that aren't shown right now, because of the limits or because the source
        // dropped: they may finish in the meantime.
        statuses = Dictionary(
            snapshots.values.flatMap(\.threads).map { ($0.id, $0.status) }, uniquingKeysWith: { $1 })
        guard let previous else { return }
        for thread in state.threads {
            guard previous[thread.id] == .running || previous[thread.id] == .waiting,
                thread.status == .error || thread.status == .done
            else { continue }
            // Whoever has the thread open marks it as seen right after the end: in that case there
            // is no need to play a sound.
            let id = thread.id
            Task { [weak self, outcomeDelay] in
                try? await Task.sleep(for: outcomeDelay)
                self?.announceOutcome(of: id)
            }
        }
    }

    private func announceOutcome(of threadId: String) {
        guard let thread = state.threads.first(where: { $0.id == threadId }) else { return }
        if thread.status == .error {
            _ = deliver(KnobAlert(kind: .error, threadId: threadId))
        } else if thread.status == .done, thread.unread == true {
            _ = deliver(KnobAlert(kind: .done, threadId: threadId))
        }
    }

    private func deliver(_ alert: KnobAlert) -> Bool {
        var delivered = false
        for listener in listeners where listener.alert(alert) { delivered = true }
        return delivered
    }
}

/// What a confirmation refers to. The program gets one at a time.
enum KnobTarget: Hashable, Sendable {
    /// A request, with its id.
    case request(String)
    /// A run to stop: the next one, in the same thread, is a different one.
    case work(threadId: String, stopId: String)

    /// The knob still sees it: the request is there, or that run can be stopped.
    func isShown(in threads: [ThreadSummary], _ waiting: [WaitingItem]) -> Bool {
        switch self {
        case .request(let id): waiting.contains { $0.requestId == id }
        case .work(let threadId, let stopId): threads.contains { $0.id == threadId && $0.stopId == stopId }
        }
    }
}

extension ThreadSummary {
    /// Writes which program it comes from. The knob shows the two names next to each other: if the
    /// program's name already names the agent, "Codex · Codex" adds nothing and only the program stays.
    fileprivate mutating func say(origin: String) {
        self.origin = origin
        let words = origin.lowercased().split(separator: " ")
        if words.starts(with: provider.lowercased().split(separator: " ")) { provider = "" }
    }

    /// The importance on the Dial: first who is waiting, last who is idle or already looked at.
    var rank: Int {
        switch status {
        case .waiting: 0
        case .error: 1
        case .done: unread == true ? 2 : 4
        case .running: 3
        case .idle: 4
        }
    }
}

extension WaitingItem {
    /// To sort the requests from the oldest: those for which nobody knows since when they have been waiting
    /// go at the end.
    var askedAt: Double { createdAt.flatMap(ISODate.parse) ?? .infinity }
}
