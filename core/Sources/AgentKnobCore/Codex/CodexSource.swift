import Foundation

/// Follows the Codex sessions open in the terminals. It acts as a second client of the shared service that `codex`
/// uses by itself (`app-server`): a request reaches the terminal and the knob together, and the first answer
/// counts. It reconnects by itself.
///
/// It follows a session only while it is waiting for the user, and then leaves it: a followed session stays loaded in
/// the service, and another program, for example T3, could not open it.
public final class CodexSource: AnsweringSource {
    private static let publishDelay = Duration.milliseconds(50)

    public nonisolated let traits = SourceTraits(
        id: "codex", name: "Codex", connection: .localSocket, isControllable: true)

    private let socket: String
    private let log: Log
    private let connections: any ConnectionMemory
    private let answerLifetime: Duration
    private let phases = Phases()

    private var reporter: SourceReporter?
    private var link: CodexLink?
    private var threads: [String: CodexThread] = [:]
    /// The last run of each session.
    private var turns: [String: CodexTurn] = [:]
    /// The sessions with something that has not been looked at yet.
    private var unread: Set<String> = []
    private var asks: [CodexRequestId: CodexAsk] = [:]
    /// Per session, the file changes of each step, which arrive before the request.
    private var changes: [String: [String: [CodexChange]]] = [:]
    /// The sessions that the bridge is rereading; true if they changed in the meantime.
    private var loading: [String: Bool] = [:]
    private var followed: Set<String> = []
    /// The sessions that the bridge is starting to follow, or is leaving.
    private var switching: Set<String> = []
    /// The requests that the user is answering.
    private var watches: [CodexRequestId: CodexWatch] = [:]
    /// Per session, the run that the bridge has already asked to stop.
    private var stopping: [String: String] = [:]
    private var publication: Task<Void, Never>?
    /// The list is complete: before that, something would seem to be missing.
    private var isReady = false
    private var lastProblem = ""

    /// - Parameters:
    ///   - connections: if it is not connected there, it opens nothing until the user connects it.
    ///   - answerLifetime: after this time an answer is no longer sent. See `T3Source`.
    public nonisolated init(
        socket: String = CodexSource.defaultSocket(), connections: any ConnectionMemory,
        answerLifetime: Duration = .seconds(3), log: @escaping Log
    ) {
        self.socket = socket
        self.connections = connections
        self.answerLifetime = answerLifetime
        self.log = log
    }

    /// Where the shared service listens.
    public nonisolated static func defaultSocket(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> String {
        let folder = environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? "\(home)/.codex"
        return "\(folder)/app-server-control/app-server-control.sock"
    }

    // MARK: Connection

    /// There is nothing to check: if the service is off, the bridge connects when it turns on.
    public func connect(with code: String?) {
        guard !connections.isConnected(id) else { return }
        connections.remember(id, isConnected: true)
        phases.restart()
    }

    public func disconnect() {
        connections.remember(id, isConnected: false)
        // At once: a confirmation halfway through must no longer be sent.
        hangUp()
        phases.restart()
    }

    public func run(reportingTo reporter: SourceReporter) async {
        self.reporter = reporter
        await phases.run {
            if self.connections.isConnected(self.id) {
                await self.follow(reporter)
            } else {
                reporter.changed(to: .notConnected)
                await Phases.rest()
            }
        }
    }

    private func follow(_ reporter: SourceReporter) async {
        reporter.changed(to: .connecting)
        lastProblem = ""
        // It is a local socket: trying often costs nothing, and whoever opens Codex sees their sessions at once.
        var retry = Retry(maximum: .seconds(5))
        var isSecondTry = false
        while !Task.isCancelled {
            let startedAt = ContinuousClock.now
            do {
                try await session()
            } catch {
                let wasReady = isReady
                hangUp()
                guard !Task.isCancelled else { return }
                // Usually it was closed: another attempt tells at once, without going through "Not responding".
                if wasReady, !isSecondTry, case LocalSocketError.closed = error {
                    isSecondTry = true
                    continue
                }
                isSecondTry = false
                reporter.changed(to: LocalSocketError.state(after: error))
                // A service that is off must not fill the log at every attempt.
                let problem = LocalSocketError.describe(error)
                if problem != lastProblem { log("Codex: \(problem)") }
                lastProblem = problem
            }
            try? await Task.sleep(for: retry.delay(afterSessionStartedAt: startedAt))
        }
    }

    /// A connection from start to end: it always finishes with an error.
    private func session() async throws -> Never {
        let link = CodexLink(try await WebSocketConnection.open(socket: socket)) { [weak self] in self?.apply($0) }
        // The user may have disconnected it while it was opening.
        guard !Task.isCancelled else {
            link.close()
            throw CancellationError()
        }
        self.link = link
        try await withThrowingTaskGroup(of: Never.self) { group in
            group.addTask { try await link.run() }
            group.addTask {
                try await self.start(link)
                while true { try await Task.sleep(for: .seconds(3600)) }
            }
            defer { group.cancelAll() }
            while let _ = try await group.next() {}
        }
        throw LocalSocketError.closed
    }

    private func start(_ link: CodexLink) async throws {
        let greeting: CodexReplies.Greeting
        let loaded: CodexReplies.Loaded
        do {
            greeting = try await link.greet()
            loaded = try await link.call(CodexRequests.loadedThreads)
        } catch let refusal as CodexRefusal {
            throw LocalSocketError.incompatible("error \(refusal.code)")
        }
        for id in loaded.data { await load(id, from: link) }
        // A request that was already there arrives shortly after: if the list were sent without it, it would look
        // answered.
        let deadline = ContinuousClock.now + .seconds(1)
        while threads.values.contains(where: isMissingAsk), .now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard link === self.link else { throw CancellationError() }
        isReady = true
        lastProblem = ""
        let version = greeting.userAgent?.firstMatch(of: #/\/(\d[\w.\-]*)/#).map { String($0.1) } ?? "?"
        log("Connected to Codex \(Texts.short(version))")
        reporter?.changed(to: .online)
        publish()
    }

    private func isMissingAsk(_ thread: CodexThread) -> Bool {
        thread.status == .active(waits: true) && !asks.values.contains { $0.threadId == thread.id }
    }

    /// At once, and without forgetting whoever is waiting for an outcome.
    private func hangUp() {
        link?.close()
        link = nil
        isReady = false
        publication?.cancel()
        publication = nil
        for watch in watches.values { watch.lose() }
        (threads, turns, unread, asks, changes) = ([:], [:], [], [:], [:])
        (loading, followed, switching, stopping) = ([:], [], [], [:])
    }

    // MARK: Updates

    private func apply(_ event: CodexEvent) {
        guard link != nil else { return }
        switch event {
        case .status(.notLoaded, let id), .closed(let id):
            forget(id)
        case .status(let status, let id):
            threads[id]?.status = status
            if status != .active(waits: true) { asks = asks.filter { $0.value.threadId != id } }
            updateFollowing(of: id)
            refresh(id)
        case .changed(let id):
            return refresh(id)
        case .ask(var ask):
            if ask.kind == .fileChange { ask.changes = ask.details.itemId.flatMap { changes[ask.threadId]?[$0] } }
            asks[ask.id] = ask
            watches[ask.id]?.repeat(ask)
        case .resolved(let id, _):
            asks[id] = nil
            watches[id]?.resolve()
        case .changes(let changes, let itemId, let threadId):
            self.changes[threadId, default: [:]][itemId] = changes
            for (id, ask) in asks where ask.kind == .fileChange && ask.threadId == threadId && ask.details.itemId == itemId {
                asks[id]?.changes = changes
            }
        case .progress(let itemId):
            for watch in watches.values { watch.progress(of: itemId) }
            return
        case .ended(let itemId, let status):
            for threadId in changes.keys { changes[threadId]?[itemId] = nil }
            for watch in watches.values { watch.progress(of: itemId, end: status) }
            return
        }
        schedulePublication()
    }

    /// Codex says that it is no longer there: what is being read is already old.
    private func forget(_ id: String) {
        if loading[id] != nil { loading[id] = true }
        remove(id)
    }

    private func remove(_ id: String) {
        threads[id] = nil
        turns[id] = nil
        changes[id] = nil
        stopping[id] = nil
        unread.remove(id)
        followed.remove(id)
        asks = asks.filter { $0.value.threadId != id }
    }

    private func refresh(_ id: String) {
        if loading[id] != nil {
            loading[id] = true
        } else if let link {
            Task { await load(id, from: link) }
        }
    }

    /// Rereads a session, and again if it changed in the meantime.
    private func load(_ id: String, from link: CodexLink) async {
        guard loading[id] == nil else { return }
        repeat {
            loading[id] = false
            do {
                let reply = try await link.call(CodexRequests.thread(id))
                // Before the first message there is none, and Codex gives an error.
                let turn = try? await link.call(CodexRequests.lastTurn(of: id)).data.first
                guard link === self.link else { return }
                // What was read may already be old.
                guard loading[id] == false else { continue }
                keep(reply, turn)
            } catch {
                guard link === self.link else { return }
                if error is CodexRefusal { remove(id) }
            }
        } while loading[id] == true
        loading[id] = nil
        updateFollowing(of: id)
        schedulePublication()
    }

    private func keep(_ reply: CodexReplies.Thread, _ turn: CodexTurn?) {
        let thread = reply.thread
        guard thread.status != .notLoaded else { return remove(thread.id) }
        threads[thread.id] = thread
        turns[thread.id] = turn
        if reply.readState?.firstUnread != nil { unread.insert(thread.id) } else { unread.remove(thread.id) }
        if stopping[thread.id] != turn?.id { stopping[thread.id] = nil }
    }

    /// Follows the session if it is waiting for the user, and leaves it as soon as it is no longer needed.
    private func updateFollowing(of id: String) {
        guard let link, !switching.contains(id) else { return }
        let isNeeded =
            threads[id]?.status == .active(waits: true) || watches.values.contains { $0.ask.threadId == id }
        guard isNeeded != followed.contains(id) else { return }
        switching.insert(id)
        Task {
            if isNeeded {
                if let reply = try? await link.call(CodexRequests.follow(id)) {
                    guard link === self.link else { return }
                    followed.insert(id)
                    // If it finished in the meantime, it must be left at once.
                    if threads[id] != nil { threads[id]?.status = reply.thread.status }
                } else {
                    // At the beginning of a session it may be too early.
                    try? await Task.sleep(for: .milliseconds(300))
                }
            } else {
                _ = try? await link.call(CodexRequests.leave(id))
                guard link === self.link else { return }
                followed.remove(id)
                // Whoever does not follow it does not know when a step ends. When following it again they arrive again.
                changes[id] = nil
            }
            guard link === self.link else { return }
            switching.remove(id)
            updateFollowing(of: id)
        }
    }

    private func schedulePublication() {
        guard publication == nil, isReady else { return }
        publication = Task {
            try? await Task.sleep(for: Self.publishDelay)
            if !Task.isCancelled { publish() }
        }
    }

    public func publishNow() {
        guard publication != nil else { return }
        publish()
    }

    private func publish() {
        publication?.cancel()
        publication = nil
        guard isReady else { return }
        let shown = CodexTranslation.translate(
            threads: threads, turns: turns, unread: unread, asks: asks.values, stopping: stopping, home: Self.home)
        reporter?.publish(.online, threads: shown.threads, waiting: shown.waiting)
    }

    private static let home = FileManager.default.homeDirectoryForCurrentUser.path

    // MARK: What the user confirms on the knob

    public func respond(to answer: KnobAnswer) async -> AnswerOutcome {
        // The clock also counts the time while the Mac is asleep.
        let deadline = ContinuousClock.now + answerLifetime
        guard let link else { return .offline }
        guard let known = asks.values.first(where: { CodexTranslation.requestId(of: $0) == answer.requestId })
        else { return .resolved }
        let watch = CodexWatch(known)
        watches[known.id] = watch
        defer {
            watches[known.id] = nil
            updateFollowing(of: known.threadId)
        }

        // The last check, an instant before sending it: Codex sends the request again, if it is still waiting.
        _ = try? await link.call(CodexRequests.follow(known.threadId), within: answerLifetime)
        guard
            await watch.wait(within: deadline - .now, until: { $0.isRepeated || $0.isResolved || $0.isLost }),
            link === self.link, !watch.isLost
        else { return .offline }
        guard !watch.isResolved else { return .resolved }
        let ask = watch.ask
        guard let thread = threads[ask.threadId] else { return .resolved }
        let current = CodexTranslation.waitingItem(
            for: ask, in: CodexTranslation.listedAncestor(of: thread, in: threads), home: Self.home)
        if let problem = AnswerDesk.problem(with: answer, to: current) {
            schedulePublication()
            return problem
        }
        let message: CodexAnswer
        var isRefusal = false
        switch answer.choice {
        case .decision(let name):
            guard let decision = CodexTranslation.decisions(for: ask).first(where: { $0.decision.name == name })?.decision
            else { return .error }
            isRefusal = decision.isRefusal
            message = .decision(decision, to: ask)
        case .answers(let labels):
            guard let values = CodexTranslation.values(of: labels, for: ask) else { return .error }
            message = .answers(values, to: ask)
        }

        guard ContinuousClock.now < deadline else {
            log("An answer from the knob was held up for too long: it was not sent")
            return .offline
        }
        guard link.send(message) else { return .offline }
        return await outcome(of: watch, isRefusal: isRefusal)
    }

    /// Codex does not confirm an answer: it only says that the request is closed, even if the terminal answered an
    /// instant earlier. Who won shows from what happens to the command.
    private func outcome(of watch: CodexWatch, isRefusal: Bool) async -> AnswerOutcome {
        // After 5 seconds the knob says anyway that the confirmation is missing.
        guard await watch.wait(within: .seconds(4), until: { $0.isResolved || $0.isLost }), !watch.isLost
        else { return .unconfirmed }
        // For a question, and for a step inside another command, Codex says nothing else. Between the last check and
        // the answer only a few thousandths of a second pass.
        guard watch.ask.kind != .question, watch.ask.details.approvalId == nil else { return .accepted }
        _ = await watch.wait(within: .seconds(1)) { $0.end != nil || $0.isRunning || $0.isLost }
        let wasRefused: Bool? =
            switch watch.end {
            case "declined": true
            case nil where !watch.isRunning: nil
            default: false
            }
        // A refusal shows at once. If it does not show, an approved command is just working silently, while for a
        // refusal there is no knowing how it went.
        guard let wasRefused else { return isRefusal || watch.isLost ? .unconfirmed : .accepted }
        return wasRefused == isRefusal ? .accepted : .resolved
    }

    public func stop(_ stop: KnobStop) async -> AnswerOutcome {
        let deadline = ContinuousClock.now + answerLifetime
        guard let link else { return .offline }
        guard let id = threads.keys.first(where: { CodexTranslation.threadId(of: $0) == stop.threadId }),
            let turn = turns[id], turn.isRunning, stopping[id] != turn.id
        else { return .resolved }
        guard CodexTranslation.stopId(of: turn.id) == stop.stopId else { return .changed }

        // As for an answer, the last check an instant before sending it.
        guard let status = try? await link.call(CodexRequests.thread(id), within: answerLifetime).thread.status,
            let current = try? await link.call(CodexRequests.lastTurn(of: id), within: answerLifetime).data.first,
            link === self.link
        else { return .offline }
        guard current.isRunning, current.id == turn.id, status == .active(waits: false) else {
            refresh(id)
            // It is asking something, or it has already started another run.
            return current.isRunning ? .changed : .resolved
        }

        guard ContinuousClock.now < deadline else {
            log("A stop from the knob was held up for too long: it was not sent")
            return .offline
        }
        do {
            _ = try await link.call(CodexRequests.interrupt(turn.id, of: id))
            // Until the state changes, it can't be asked twice.
            stopping[id] = turn.id
            schedulePublication()
            return .accepted
        } catch is CodexNotSent {
            return .offline
        } catch is CodexRefusal {
            // Codex refuses it if that run is no longer in progress.
            guard let last = try? await link.call(CodexRequests.lastTurn(of: id)).data.first else { return .unconfirmed }
            refresh(id)
            return last.id == turn.id && last.isRunning ? .error : .resolved
        } catch {
            // When in doubt, Codex may have carried it out.
            return .unconfirmed
        }
    }
}
