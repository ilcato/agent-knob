import Foundation

/// Follows the Claude Code sessions open in the terminals and in the Claude desktop app. The state comes from `claude agents`; what a session is
/// asking is brought by the `PermissionRequest` hook, which then waits for the answer while the dialog in the
/// terminal stays open. The first answer counts.
///
/// An agent can't be stopped: Claude Code has no way to do it from outside.
public final class ClaudeSource: AnsweringSource {
    /// Two requests born together arrive one after the other.
    private static let publishDelay = Duration.milliseconds(100)
    /// How long can pass between a request and its dialog, in milliseconds. If the dialog does not open, the hook may
    /// be delaying it, and must be let go.
    private static let dialogDelay = 1500.0
    /// Between one read and the next, if nobody is waiting and if somebody is: `claude agents` starts a program every
    /// time.
    private static let readInterval = (idle: Duration.seconds(1), waiting: Duration.milliseconds(400))
    /// How long a decision is valid, from when it is sent.
    private static let decisionLifetime = Duration.seconds(2)
    /// After an answer, how long to wait before saying that the session is still asking something.
    private static let settling = 1000.0

    public nonisolated let traits = SourceTraits(
        id: "claude", name: "Claude Code", connection: .settings, isControllable: true, canStop: false)

    private let environment: [String: String]
    private let userFolder: String
    /// The `claude` command, from when it was found.
    private var program: ClaudeProgram?
    private let settings: ClaudeSettings
    private let socket: String
    /// Where Claude Code records the sessions: it only serves to know when to ask for them again.
    private let sessionsFolder: String
    private let log: Log
    private let connections: any ConnectionMemory
    private let answerLifetime: Duration
    private let phases = Phases()

    /// A hook that is waiting for the answer.
    private struct Pending {
        let ask: ClaudeAsk
        let caller: ClaudeHookServer.Caller
        /// After it arrived, the session was seen waiting.
        var isConfirmed = false
        /// Another one arrived from the same session: the terminal may have already answered this one.
        var isSuspended = false
        /// The user's decision has already been sent. No other one is sent, not even if there is no knowing how this
        /// one went: the hook reads only one.
        var isDecided = false
        /// The hook did not deliver it in time.
        var isLost = false
    }

    /// Times are those of `now`, unless stated otherwise.
    private struct Session {
        var data: ClaudeSession
        /// Since when it has been in this state, if the bridge saw it change. Epoch milliseconds.
        var since: Double?
        var pending: [Pending] = []
        /// What the subagents asked: it is visible, but it can be answered only from the terminal.
        var observed: [ClaudeAsk] = []
        /// Since when the bridge has seen it waiting, and for which time.
        var waitingSeen: (at: Double, number: Int)?
        /// The last request that the knob answered.
        var lastDecided: Int?
        /// Before then there is no knowing whether it is still waiting for an earlier request.
        var settlesAt = 0.0
    }

    private var reporter: SourceReporter?
    private var server: ClaudeHookServer?
    private var sessions: [String: Session] = [:]
    /// The sessions driven by another program, which the bridge does not show.
    private var driven: [Int: (startedAt: Double?, isDriven: Bool)] = [:]
    /// When the last applied read started.
    private var readAt = -1.0
    private var nextNumber = 1
    private var isPoked = false
    /// The confirmations whose outcome is awaited.
    private var deciding: [ClaudeHookServer.Caller: CheckedContinuation<Bool, Never>] = [:]
    private var publication: Task<Void, Never>?
    private var isReady = false
    private var lastProblem = ""

    /// - Parameters:
    ///   - hook: the program to put in the Claude Code settings.
    ///   - socket: where to listen to the hook. Its folder becomes accessible only to the user.
    ///   - connections: if it is not connected there, it does nothing until the user connects it.
    ///   - answerLifetime: after this time an answer is no longer sent. See `T3Source`.
    public nonisolated init(
        hook: String, socket: String, connections: any ConnectionMemory,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: String = FileManager.default.homeDirectoryForCurrentUser.path,
        answerLifetime: Duration = .seconds(3), log: @escaping Log
    ) {
        let folder = environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : $0 } ?? "\(home)/.claude"
        self.environment = environment
        userFolder = home
        settings = ClaudeSettings(file: URL(filePath: "\(folder)/settings.json"), program: hook, socket: socket)
        sessionsFolder = "\(folder)/sessions"
        self.socket = socket
        self.connections = connections
        self.answerLifetime = answerLifetime
        self.log = log
    }

    // MARK: Connection

    public nonisolated var settingsChange: SettingsChange? { settings.change }

    /// Adds the hook to the Claude Code settings: the user has seen beforehand what it is.
    public func connect(with code: String?) throws(ConnectionError) {
        guard findProgram() != nil else { throw ConnectionError(.notInstalled, "\(ClaudeProgram.Failure.missing)") }
        do { try settings.install() } catch { throw Self.connectionError(error) }
        connections.remember(id, isConnected: true)
        phases.restart()
    }

    /// The user may have installed it, or moved it, later.
    private func findProgram() -> ClaudeProgram? {
        if let program, FileManager.default.isExecutableFile(atPath: program.path) { return program }
        program = ClaudeProgram.find(environment: environment, home: userFolder)
        return program
    }

    /// Removes the hook. If it can't, it says so, but at once the hook no longer finds the bridge and does nothing.
    public func disconnect() throws {
        connections.remember(id, isConnected: false)
        hangUp()
        phases.restart()
        do { try settings.uninstall() } catch { throw Self.connectionError(error) }
    }

    private static func connectionError(_ failure: ClaudeSettings.Failure) -> ConnectionError {
        ConnectionError(failure == .hooksDisabled ? .settingsDisabled : .settings, failure.description)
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
        var retry = Retry()
        while !Task.isCancelled {
            let startedAt = ContinuousClock.now
            do {
                try await session()
            } catch {
                hangUp()
                guard !Task.isCancelled else { return }
                reporter.changed(to: Self.state(after: error))
                let problem = Self.describe(error)
                if problem != lastProblem { log("Claude Code: \(problem)") }
                lastProblem = problem
                // If the hook comes back, or the user connects again, it shows at once.
                if error is HookMissing {
                    while !Task.isCancelled, settings.isInstalled != true { try? await Task.sleep(for: .seconds(1)) }
                    continue
                }
            }
            try? await Task.sleep(for: retry.delay(afterSessionStartedAt: startedAt))
        }
    }

    /// Somebody removed the hook, or the app was moved: without it there is no way to answer, and nothing is shown
    /// halfway.
    private struct HookMissing: Error {}

    private static func state(after error: any Error) -> SourceState {
        switch error {
        case is HookMissing: .revoked
        case ClaudeProgram.Failure.missing: .notRunning
        case ClaudeProgram.Failure.failed, is DecodingError: .incompatible
        default: .offline
        }
    }

    private static func describe(_ error: any Error) -> String {
        switch error {
        case is HookMissing: "the hook is missing from its settings. It must be connected again."
        case let error as ClaudeProgram.Failure: error.description
        case is DecodingError: "claude agents returned data that the bridge does not recognize"
        default: "can't listen to the hook (\(type(of: error)))"
        }
    }

    private func session() async throws -> Never {
        guard let program = findProgram() else { throw ClaudeProgram.Failure.missing }
        try checkHook()
        driven = [:]
        let server = try await ClaudeHookServer.listen(on: socket)
        // The user may have disconnected it while it was opening.
        guard !Task.isCancelled else {
            server.close()
            throw CancellationError()
        }
        self.server = server
        try await withThrowingTaskGroup(of: Never.self) { group in
            group.addTask {
                for await event in server.events { await self.handle(event) }
                throw CancellationError()
            }
            group.addTask {
                while true {
                    try await self.checkHook()
                    // Before reading: what changes in the meantime must be read again.
                    let trace = await self.sessionsTrace()
                    try await self.refresh(program)
                    try await self.waitForChange(from: trace)
                }
            }
            defer { group.cancelAll() }
            while let _ = try await group.next() {}
        }
        throw CancellationError()
    }

    private func checkHook() throws {
        if settings.isInstalled == false { throw HookMissing() }
    }

    /// At once: the waiting hooks exit without deciding.
    private func hangUp() {
        server?.close()
        server = nil
        isReady = false
        publication?.cancel()
        publication = nil
        sessions = [:]
        for decision in deciding.values { decision.resume(returning: false) }
        deciding = [:]
    }

    // MARK: State

    /// Milliseconds that always go forward, even if the user changes the time.
    private static func now() -> Double { (ContinuousClock.now - origin) / .milliseconds(1) }
    private static let origin = ContinuousClock.now
    /// The one to show.
    private static func date() -> Double { Date().timeIntervalSince1970 * 1000 }

    /// Waits until it is worth rereading the sessions. The signal is the folder where Claude Code records them, which
    /// is not documented: if it never changes, or is not there, they are still reread every now and then.
    private func waitForChange(from before: [String: Date]) async throws {
        let settings = settingsTrace()
        let isWaiting = sessions.values.contains { $0.data.isWaiting || !$0.pending.isEmpty }
        let limit = Duration.seconds(isWaiting || before.isEmpty ? 2 : 10)
        let start = ContinuousClock.now
        let deadline = start + limit
        while ContinuousClock.now < deadline, !isPoked, sessionsTrace() == before, settingsTrace() == settings {
            try await Task.sleep(for: .milliseconds(200))
        }
        // The folder can change continuously.
        let pause = isWaiting ? Self.readInterval.waiting : Self.readInterval.idle
        while !isPoked, ContinuousClock.now < start + pause { try await Task.sleep(for: .milliseconds(100)) }
    }

    private func sessionsTrace() -> [String: Date] {
        let files = FileManager.default
        let names = (try? files.contentsOfDirectory(atPath: sessionsFolder)) ?? []
        return Dictionary(
            names.filter { $0.hasSuffix(".json") }.compactMap { name in
                let attributes = try? files.attributesOfItem(atPath: "\(sessionsFolder)/\(name)")
                return (attributes?[.modificationDate] as? Date).map { (name, $0) }
            }, uniquingKeysWith: { $1 })
    }

    /// Somebody removing the hook, or changing something else in the settings.
    private func settingsTrace() -> Date? {
        let file = settings.file.resolvingSymlinksInPath().path
        return (try? FileManager.default.attributesOfItem(atPath: file))?[.modificationDate] as? Date
    }

    private func refresh(_ program: ClaudeProgram) async throws {
        isPoked = false
        let startedAt = Self.now()
        let list = try await program.sessions()
        var shown: [ClaudeSession] = []
        for session in list where session.pid != nil {
            if await !isDriven(session) { shown.append(session) }
        }
        // A read older than the one already applied says nothing new.
        guard server != nil, startedAt > readAt else { return }
        readAt = startedAt
        apply(shown, readAt: startedAt)
        if !isReady {
            isReady = true
            lastProblem = ""
            log("Connected to Claude Code")
            reporter?.changed(to: .online)
            publish()
        } else {
            schedulePublication()
        }
    }

    /// Another program drives it. If there is no way to know, it is as if it were so.
    private func isDriven(_ session: ClaudeSession) async -> Bool {
        guard let pid = session.pid else { return true }
        // A number can pass to another process.
        if let known = driven[pid], known.startedAt == session.startedAt { return known.isDriven }
        guard let isDriven = await ClaudeProgram.isDriven(pid) else { return true }
        driven[pid] = (session.startedAt, isDriven)
        return isDriven
    }

    private func apply(_ list: [ClaudeSession], readAt: Double) {
        var next: [String: Session] = [:]
        for data in list {
            var session = sessions.removeValue(forKey: data.sessionId) ?? Session(data: data)
            if session.data.status != data.status { session.since = Self.date() }
            session.data = data
            if data.isWaiting {
                for index in session.pending.indices where session.pending[index].ask.arrivedAt < readAt {
                    session.pending[index].isConfirmed = true
                }
                if session.waitingSeen == nil {
                    session.waitingSeen = (Self.now(), nextNumber)
                    nextNumber += 1
                }
                resume(&session)
            } else {
                session.waitingSeen = nil
                // The dialog closed: the terminal answered. The hook, if the answer was "Yes", does not know.
                let isOver = { (ask: ClaudeAsk, isConfirmed: Bool) in
                    ask.arrivedAt < readAt - (isConfirmed ? 0 : Self.dialogDelay)
                }
                for old in session.pending where isOver(old.ask, old.isConfirmed) { old.caller.release() }
                session.pending.removeAll { isOver($0.ask, $0.isConfirmed) }
                session.observed.removeAll { isOver($0, false) }
            }
            next[data.sessionId] = session
        }
        // The closed sessions.
        for session in sessions.values { for old in session.pending { old.caller.release() } }
        sessions = next
    }

    /// After the most recent request closed, the session is still waiting: if only one earlier request is left, it is
    /// that one. If there are more there is no knowing which, and it stays with the terminal.
    private func resume(_ session: inout Session) {
        guard session.pending.last?.isSuspended == true, readAt >= session.settlesAt else { return }
        if session.pending.count == 1 {
            session.pending[0].isSuspended = false
        } else {
            for old in session.pending { old.caller.release() }
            session.pending = []
        }
    }

    // MARK: Hook

    private func handle(_ event: ClaudeHookServer.Event) async {
        switch event {
        case .ask(let request, let caller):
            if sessions[request.sessionId] != nil { return add(request, from: caller) }
            // A session just opened, or one that the bridge does not show.
            Task {
                if let program { try? await refresh(program) }
                if sessions[request.sessionId] != nil { add(request, from: caller) } else { caller.release() }
            }
        case .ended(let caller, let isDone):
            deciding.removeValue(forKey: caller)?.resume(returning: isDone)
            remove(caller)
        }
    }

    private func add(_ request: ClaudeRequest, from caller: ClaudeHookServer.Caller) {
        // While the session was being looked for, the hook may have given up.
        guard caller.isOpen || request.agentId != nil else { return }
        let path = request.toolName == "Write" ? request.toolInput.fields?["file_path"]?.text : nil
        let folder = sessions[request.sessionId]?.data.cwd
        let ask = ClaudeAsk(
            number: nextNumber, request: request, askedAt: Self.date(), arrivedAt: Self.now(),
            isOverwriting: path.map(FileManager.default.fileExists) ?? false,
            otherFolder: request.cwd == folder ? nil : request.cwd)
        nextNumber += 1
        if request.agentId != nil {
            // The dialog opens only when the hook has finished.
            caller.release()
            sessions[request.sessionId]?.observed.append(ask)
        } else {
            for index in sessions[request.sessionId]!.pending.indices {
                sessions[request.sessionId]!.pending[index].isSuspended = true
            }
            sessions[request.sessionId]!.pending.append(Pending(ask: ask, caller: caller))
            caller.hold()
        }
        isPoked = true
        schedulePublication()
    }

    private func remove(_ caller: ClaudeHookServer.Caller) {
        for (id, session) in sessions {
            guard let index = session.pending.firstIndex(where: { $0.caller == caller }) else { continue }
            sessions[id]?.pending.remove(at: index)
            sessions[id]?.settlesAt = Self.now() + Self.settling
            isPoked = true
            schedulePublication()
        }
    }

    // MARK: Publishing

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
        let shown = sessions.values.map { session in
            var summary = ClaudeTranslation.summary(of: session.data, since: session.since, home: Self.home)
            let waiting = Self.waiting(session)
            // The hook arrives before Claude Code records that the session is waiting.
            if waiting != nil, summary.status != .waiting {
                summary.status = .waiting
                summary.since = nil
            }
            return (summary, waiting.map { ClaudeTranslation.waitingItem(for: $0, in: session.data.sessionId, home: Self.home) }, session.data.startedAt ?? 0)
        }.sorted { ($0.0.rank, -$0.2, $0.0.id) < ($1.0.rank, -$1.2, $1.0.id) }.prefix(KnobProtocol.Limits.threads)
        let waiting = shown.compactMap(\.1).sorted { $0.askedAt < $1.askedAt }.prefix(KnobProtocol.Limits.waiting)
        reporter?.publish(.online, threads: shown.map(\.0), waiting: Array(waiting))
    }

    /// What the session is asking now, as far as is known.
    private static func waiting(_ session: Session) -> ClaudeTranslation.Waiting? {
        let observed = session.observed.last
        if let last = session.pending.last, !last.isSuspended, last.ask.arrivedAt > observed?.arrivedAt ?? -1 {
            return .ask(last.ask, isAnswerable: !last.isLost)
        }
        guard let seen = session.waitingSeen else { return nil }
        if session.pending.isEmpty, session.observed.count == 1, let observed { return .ask(observed, isAnswerable: false) }
        // In a moment the hook may arrive, or the outcome of an answer.
        guard now() > max(seen.at + dialogDelay, session.settlesAt + dialogDelay) else { return nil }
        return .unknown(seen.number, since: session.since)
    }

    private static let home = FileManager.default.homeDirectoryForCurrentUser.path

    // MARK: What the user confirms on the knob

    private func pending(_ requestId: String) -> Pending? {
        sessions.values.compactMap(\.pending.last).first {
            !$0.isSuspended && ClaudeTranslation.requestId(of: $0.ask) == requestId
        }
    }

    public func respond(to answer: KnobAnswer) async -> AnswerOutcome {
        // The clock also counts the time while the Mac is asleep.
        let deadline = ContinuousClock.now + answerLifetime
        guard let server, let program else { return .offline }
        guard let known = pending(answer.requestId) else { return .resolved }
        guard !known.isDecided else { return .readOnly }
        let sessionId = known.ask.request.sessionId

        // The last check, an instant before sending it: the session is still waiting, and for this request.
        guard await read(program, before: deadline), self.server?.isSame(as: server) == true else { return .offline }
        guard let current = pending(answer.requestId), sessions[sessionId]?.data.isWaiting == true else { return .resolved }
        let item = ClaudeTranslation.waitingItem(
            for: .ask(current.ask, isAnswerable: true), in: sessionId, home: Self.home)
        if let problem = AnswerDesk.problem(with: answer, to: item) { return problem }
        let decision: ClaudeDecision
        switch answer.choice {
        case .decision("accept"): decision = .allow
        case .decision("decline"): decision = .deny
        case .decision("cancel"): decision = .cancel
        case .decision: return .error
        case .answers(let labels):
            guard let values = ClaudeTranslation.values(of: labels, for: current.ask) else { return .error }
            decision = .answers(values, to: current.ask.request.toolInput)
        }

        guard ContinuousClock.now < deadline else {
            log("An answer from the knob was held up for too long: it was not sent")
            return .offline
        }
        guard !current.isDecided, let index = sessions[sessionId]?.pending.firstIndex(where: { $0.caller == current.caller }),
            (try? current.caller.decide(decision, within: Self.decisionLifetime)) != nil
        else { return .error }
        sessions[sessionId]?.pending[index].isDecided = true
        sessions[sessionId]?.lastDecided = current.ask.number
        // The hook confirms that it delivered it, then finishes.
        let timeout = Task {
            try? await Task.sleep(for: Self.decisionLifetime)
            if !Task.isCancelled { deciding.removeValue(forKey: current.caller)?.resume(returning: false) }
        }
        let isDelivered = await withCheckedContinuation { deciding[current.caller] = $0 }
        timeout.cancel()
        guard isDelivered else {
            // It stays visible, but from here on it is answered from the terminal.
            if let index = sessions[sessionId]?.pending.firstIndex(where: { $0.caller == current.caller }) {
                sessions[sessionId]?.pending[index].isLost = true
            }
            schedulePublication()
            return .unconfirmed
        }
        return await hasTakenEffect(current.ask, on: server, program) ? .accepted : .unconfirmed
    }

    /// Claude Code does not confirm a decision. If it was still in time, the session stops waiting, or asks something
    /// new. If it keeps waiting for an earlier request there is no way to tell: the terminal may have already answered
    /// this one.
    private func hasTakenEffect(
        _ ask: ClaudeAsk, on server: ClaudeHookServer, _ program: ClaudeProgram
    ) async -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(2500)
        repeat {
            guard await read(program, before: deadline) else { continue }
            guard self.server?.isSame(as: server) == true else { return false }
            guard let session = sessions[ask.request.sessionId] else { return true }
            // From here on, what is seen may depend on another answer.
            guard session.lastDecided == ask.number else { return false }
            guard session.data.isWaiting else { return true }
            if (session.pending.map(\.ask) + session.observed).contains(where: { $0.number > ask.number }) { return true }
            try? await Task.sleep(for: .milliseconds(50))
        } while ContinuousClock.now < deadline
        return false
    }

    /// Rereads the sessions, but does not wait beyond that moment.
    private func read(_ program: ClaudeProgram, before deadline: ContinuousClock.Instant) async -> Bool {
        await withCheckedContinuation { continuation in
            var waiting: CheckedContinuation<Bool, Never>? = continuation
            func finish(_ isRead: Bool) {
                waiting?.resume(returning: isRead)
                waiting = nil
            }
            Task { @BridgeActor in finish((try? await refresh(program)) != nil) }
            Task { @BridgeActor in
                try? await Task.sleep(until: deadline, clock: .continuous)
                finish(false)
            }
        }
    }

    /// A session in the terminal can't be stopped from outside.
    public func stop(_ stop: KnobStop) async -> AnswerOutcome { .readOnly }
}
