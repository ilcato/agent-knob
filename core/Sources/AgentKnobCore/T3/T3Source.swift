import Foundation
import OrderedCollections

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Follows T3 Code: list of the threads from `subscribeShell`, details of the pending requests from
/// `getThreadProjection`. It reconnects by itself, and forwards what the user confirms on the knob
/// (`T3Commands`).
///
/// There is one connection, with all the permissions: if one is missing it doesn't work halfway, it
/// must be made again.
public final class T3Source: AnsweringSource {
    /// A working agent updates its thread several times per second.
    private static let publishDelay = Duration.milliseconds(150)

    public nonisolated let traits = SourceTraits(
        id: "t3", name: "T3 Code", shortName: "T3", connection: .code, isControllable: true)

    private let store: any ConfigStore
    /// Where to look for T3 when the pairing code doesn't say.
    private let url: String
    private let log: Log
    private let answerLifetime: Duration
    private let phases = Phases()
    /// How many times the user has disconnected T3: a code still in transit must not connect it again.
    private var disconnections = 0

    private var reporter: SourceReporter?
    private var rpc: T3Rpc?
    /// The permission that T3 has just denied, even though the code had given it.
    private var denied: T3Permission?
    /// In the order T3 sends them.
    private var threads: OrderedDictionary<String, T3Thread> = [:]
    private var projects: [String: T3Project] = [:]
    private var details: [String: T3Requests] = [:]
    /// Threads whose details are being read; true if they have changed in the meantime.
    private var loading: [String: Bool] = [:]
    /// For each thread, the run that has already been asked to stop, from here or from the computer, or
    /// that has finished. It is valid as long as the list says it is in progress.
    private var stopping: [String: String] = [:]
    private var publication: Task<Void, Never>?
    private var lastProblem = ""

    public nonisolated static let defaultURL = "http://127.0.0.1:3773"

    /// - Parameter answerLifetime: after this time an answer is no longer sent. After 5 seconds the knob
    ///   tells the user that the confirmation didn't arrive: sending it later would contradict it.
    public nonisolated init(
        store: any ConfigStore, url: String = T3Source.defaultURL, answerLifetime: Duration = .seconds(3),
        log: @escaping Log
    ) {
        self.store = store
        self.url = url
        self.answerLifetime = answerLifetime
        self.log = log
    }

    // MARK: Pairing

    /// Uses up the code and saves the credentials, which are valid at the next launches too. If something
    /// goes wrong, the previous ones stay as they were.
    public func connect(with code: String?) async throws(ConnectionError) {
        let (code, origin) = try T3Auth.parsePairingInput(code ?? "")
        let disconnections = disconnections
        do {
            let credentials = try await T3Auth.pair(with: origin ?? url, code: code)
            // The user may have canceled, or disconnected T3, while T3 was responding.
            try Task.checkCancellation()
            guard disconnections == self.disconnections else { throw CancellationError() }
            try store.save(credentials)
        } catch {
            throw ConnectionError(error)
        }
        phases.restart()
    }

    /// Forgets the credentials. In T3 the access stays among the authorized clients until the user
    /// deletes it there.
    public func disconnect() throws {
        disconnections += 1
        try store.removeCredentials()
        hangUp()
        phases.restart()
    }

    // MARK: Connection

    public func run(reportingTo reporter: SourceReporter) async {
        self.reporter = reporter
        await phases.run {
            if self.isConnected { await self.follow(reporter) } else { await self.rest(reporter) }
        }
    }

    /// The credentials are there. If they can't be read, they can't be said to be missing.
    private var isConnected: Bool {
        do { return try store.credentials() != nil } catch { return true }
    }

    /// Waits for a pairing.
    private func rest(_ reporter: SourceReporter) async {
        (threads, projects, details, stopping) = ([:], [:], [:], [:])
        reporter.changed(to: .notConnected)
        try? await store.newCredentials(insteadOf: nil)
    }

    private func follow(_ reporter: SourceReporter) async {
        reporter.changed(to: .connecting)
        lastProblem = ""
        var retry = Retry()
        while !Task.isCancelled {
            let startedAt = ContinuousClock.now
            let token = try? store.credentials()?.accessToken
            do {
                try await session()
            } catch {
                guard !Task.isCancelled else { return }
                let state = Self.state(after: error)
                if state == .revoked || state == .incomplete {
                    // Retrying is no use: another code is needed, or the user has disconnected it.
                    guard isConnected else { return }
                    log("\(T3Link.describe(error)). It must be connected again.")
                    reporter.changed(to: state)
                    try? await store.newCredentials(insteadOf: token)
                    retry = Retry()
                    continue
                }
                reporter.changed(to: state)
                // A T3 that is off must not fill the log at every attempt.
                let problem = T3Link.describe(error)
                if problem != lastProblem { log("T3: \(problem). Retrying.") }
                lastProblem = problem
            }
            try? await Task.sleep(for: retry.delay(afterSessionStartedAt: startedAt))
        }
    }

    private static func state(after error: any Error) -> SourceState {
        switch error {
        case T3Error.pairingRequired: .revoked
        case T3Error.missingPermission: .incomplete
        case T3Error.incompatible: .incompatible
        default: .offline
        }
    }

    /// A connection from beginning to end: it always ends with an error.
    private func session() async throws -> Never {
        guard let credentials = try store.credentials() else {
            throw T3Error.pairingRequired("The bridge isn't connected to T3")
        }
        let link = try await T3Link.open(credentials, in: store)
        let (rpc, descriptor) = (link.rpc, link.descriptor)
        self.rpc = rpc
        denied = nil
        defer {
            publication?.cancel()
            publication = nil
            self.rpc = nil
            loading = [:]
        }
        lastProblem = ""
        reporter?.changed(to: .online)
        log("Connected to T3 Code \(descriptor.serverVersion ?? "?") (\(descriptor.label ?? "?"))")

        struct Options: Encodable {
            var omitIdleSubagents: Bool?
            var omitOlderSettled: Bool?
        }
        let options = Options(
            omitIdleSubagents: descriptor.capabilities?.shellThreadFamilies == true ? true : nil,
            omitOlderSettled: descriptor.capabilities?.shellOlderSettled == true ? true : nil)
        do {
            try await withThrowingTaskGroup(of: Never.self) { group in
                group.addTask { try await rpc.run() }
                group.addTask { [store, log] in try await T3Link.renewPeriodically(in: store, log: log) }
                group.addTask {
                    try await rpc.subscribe("orchestration.subscribeShell", options) { self.apply($0) }
                    throw T3Error.unexpected("T3 closed the stream of updates")
                }
                defer { group.cancelAll() }
                while let _ = try await group.next() {}
            }
        } catch {
            if case T3Error.missingPermission = error { deny(.read, through: rpc) }
            guard let denied else { throw error }
            throw T3Error.missingPermission("T3 no longer grants \(denied.rawValue)")
        }
        throw CancellationError()
    }

    /// T3 denied a permission once connected. It isn't off: retrying is no use. The bridge remembers
    /// it, otherwise at the next launch everything would seem fine until the first confirmation.
    private func deny(_ permission: T3Permission, through rpc: T3Rpc) {
        guard rpc === self.rpc, denied == nil else { return }
        denied = permission
        if let current = try? store.credentials() {
            var reduced = current
            reduced.scopes?.removeAll { $0 == permission.rawValue }
            _ = try? store.replace(current, with: reduced)
        }
        hangUp()
    }

    /// Right away: a confirmation that is halfway there must no longer be sent.
    private func hangUp() {
        rpc?.close()
        rpc = nil
    }

    // MARK: Updates

    private func apply(_ item: T3ShellItem) {
        switch item {
        case .snapshot(let projects, let threads):
            self.projects = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            self.threads = OrderedDictionary(threads.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            for thread in threads {
                refreshDetails(of: thread)
                refreshStopping(of: thread)
            }
        case .partialSnapshot(let projects):
            for project in projects { self.projects[project.id] = project }
        case .projectUpdated(let project):
            projects[project.id] = project
        case .projectRemoved(let id):
            projects[id] = nil
        case .threadUpdated(let thread, isActive: true):
            threads[thread.id] = thread
            refreshDetails(of: thread)
            refreshStopping(of: thread)
        case .threadUpdated(let thread, isActive: false):
            forget(thread.id)
        case .threadRemoved(let id):
            forget(id)
        case .other:
            return
        }
        schedulePublication()
    }

    private func forget(_ threadId: String) {
        threads[threadId] = nil
        details[threadId] = nil
        stopping[threadId] = nil
    }

    /// T3 says whether the stop was requested only for the latest run. If the user writes a message
    /// while the agent is stopping, the latest one is the new one, in the queue: a second stop would
    /// block it.
    private func refreshStopping(of thread: T3Thread) {
        if thread.latestRunStopRequested == true, let runId = thread.activeRunId, runId == thread.latestRunId {
            stopping[thread.id] = runId
        } else if stopping[thread.id] != thread.activeRunId {
            stopping[thread.id] = nil
        }
    }

    private func refreshDetails(of thread: T3Thread) {
        guard thread.hasPendingRequest else {
            details[thread.id] = nil
            return
        }
        if loading[thread.id] != nil {
            loading[thread.id] = true
        } else if let rpc {
            loading[thread.id] = false
            Task { await loadDetails(of: thread.id, from: rpc) }
        }
    }

    private func loadDetails(of threadId: String, from rpc: T3Rpc) async {
        do {
            let requests = try await self.requests(of: threadId, from: rpc)
            guard rpc === self.rpc else { return }
            if threads[threadId]?.hasPendingRequest == true {
                details[threadId] = requests
                schedulePublication()
            }
        } catch {
            guard rpc === self.rpc else { return }
            log("T3: details not read: \(T3Link.describe(error))")
        }
        let hasChanged = loading.removeValue(forKey: threadId) == true
        if hasChanged, let thread = threads[threadId] { refreshDetails(of: thread) }
    }

    private func requests(
        of threadId: String, from rpc: T3Rpc, within limit: Duration? = nil
    ) async throws -> T3Requests {
        var requests: T3Requests = try await read(
            ["runtimeRequests", "turnItems"], of: threadId, from: rpc, within: limit)
        requests.turnItems.removeAll { !$0.isRequest }
        return requests
    }

    private struct PartQuery: Encodable {
        let threadId: String
        let fields: [String]
        let omitCheckpointFiles = true
        let acceptPrunedOffWindowMessages = true
    }

    /// A part of a thread, read right now from T3.
    private func read<Part: Decodable & Sendable>(
        _ fields: [String], of threadId: String, from rpc: T3Rpc, within limit: Duration?
    ) async throws -> Part {
        do {
            return try await rpc.call(
                "orchestration.getThreadProjection", PartQuery(threadId: threadId, fields: fields),
                returning: Part.self, within: limit)
        } catch T3Error.missingPermission(let message) {
            deny(.read, through: rpc)
            throw T3Error.missingPermission(message)
        }
    }

    /// Sends T3 what the user has confirmed, only once.
    private func send(_ command: some T3Commands.Command, through rpc: T3Rpc) async -> T3Commands.Delivery {
        let delivery = await T3Commands.send(command, through: rpc, log: log)
        if case .notAllowed = delivery { deny(.operate, through: rpc) }
        return delivery
    }

    private func schedulePublication() {
        // Without a connection the state isn't current: an outcome that arrives later must not make it look
        // so.
        guard publication == nil, rpc != nil else { return }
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
        let shown = Translation.translate(
            threads: threads, projects: projects, details: details,
            now: Date().timeIntervalSince1970 * 1000, home: Self.home, stopping: stopping)
        reporter?.publish(.online, threads: shown.threads, waiting: shown.waiting)
    }

    private static let home = FileManager.default.homeDirectoryForCurrentUser.path

    // MARK: What the user confirms on the knob

    public func respond(to answer: KnobAnswer) async -> AnswerOutcome {
        // This clock also counts the time the Mac spends asleep.
        let deadline = ContinuousClock.now + answerLifetime
        guard let rpc else { return .offline }
        // As in `Translation`: if two threads have the same request, the last one counts.
        guard
            let thread = threads.values.last(where: { thread in
                thread.hasPendingRequest
                    && details[thread.id]?.runtimeRequests.contains { $0.id == answer.requestId && $0.isPending } == true
            })
        else { return .resolved }
        let threadId = thread.id

        // The last check, an instant before sending it: T3 may have changed the request without the state
        // sent to the knob saying so yet.
        guard let requests = try? await self.requests(of: threadId, from: rpc, within: answerLifetime),
            rpc === self.rpc
        else { return .offline }
        details[threadId] = requests
        guard let request = requests.runtimeRequests.first(where: { $0.id == answer.requestId }), request.isPending
        else {
            schedulePublication()
            return .resolved
        }
        let source = requests.item(for: request)
        let current = Translation.waitingItem(
            for: request, source, threadId: Translation.listedAncestor(of: thread, in: threads).id,
            home: Self.home)
        if let problem = AnswerDesk.problem(with: answer, to: current) {
            schedulePublication()
            return problem
        }
        let command: T3Commands.Respond
        switch answer.choice {
        case .decision(let decision):
            command = .init(threadId: threadId, requestId: request.id, decision: decision)
        case .answers(let labels):
            guard let values = Translation.values(of: labels, for: source?.questions ?? []) else { return .error }
            command = .init(threadId: threadId, requestId: request.id, answers: values)
        }

        guard ContinuousClock.now < deadline else {
            log("An answer from the knob was held up for too long: it was not sent")
            return .offline
        }
        switch await send(command, through: rpc) {
        case .accepted: return .accepted
        case .notSent: return .offline
        case .notAllowed: return .readOnly
        case .unknown: return .unconfirmed
        case .refused:
            // T3 doesn't tell the reasons apart, and can give an error even after recording the answer:
            // it is the request that says how it went.
            guard let requests = try? await self.requests(of: threadId, from: rpc) else { return .unconfirmed }
            if rpc === self.rpc {
                details[threadId] = requests
                schedulePublication()
            }
            let isPending = requests.runtimeRequests.contains { $0.id == request.id && $0.isPending }
            return isPending ? .error : .resolved
        }
    }

    public func stop(_ stop: KnobStop) async -> AnswerOutcome {
        let deadline = ContinuousClock.now + answerLifetime
        guard let rpc else { return .offline }
        let threadId = stop.threadId
        // Finished, or someone is already stopping it from the computer.
        guard let thread = threads[threadId], let runId = Translation.stoppableRun(of: thread, stopping: stopping)
        else { return .resolved }
        guard Translation.stopId(of: runId) == stop.stopId else { return .changed }

        // As for an answer, the last check an instant before sending it.
        // If the latest run is a different one, the list doesn't say whether this one is already
        // stopping.
        let fields = thread.latestRunId == runId ? ["runs"] : ["runs", "turnItems"]
        guard let runs: T3Runs = try? await read(fields, of: threadId, from: rpc, within: answerLifetime),
            rpc === self.rpc
        else { return .offline }
        let isStopping = runs.isStopRequested(for: runId)
        guard runs.activeId == runId, !isStopping else {
            hideStop(of: runId, in: threadId)
            return runs.activeId == nil || isStopping ? .resolved : .changed
        }

        guard ContinuousClock.now < deadline else {
            log("A stop from the knob was held up for too long: it was not sent")
            return .offline
        }
        switch await send(T3Commands.Interrupt(threadId: threadId, runId: runId), through: rpc) {
        case .accepted:
            // The agent can take a while: in the meantime it can't be asked twice.
            hideStop(of: runId, in: threadId)
            return .accepted
        case .notSent: return .offline
        case .notAllowed: return .readOnly
        case .unknown: return .unconfirmed
        case .refused:
            // As for an answer, it is T3 that says how it went: it may have recorded the stop despite the
            // error.
            guard let runs: T3Runs = try? await read(["runs", "turnItems"], of: threadId, from: rpc, within: nil)
            else { return .unconfirmed }
            let isStopping = runs.isStopRequested(for: runId)
            if runs.activeId == runId, !isStopping { return .error }
            hideStop(of: runId, in: threadId)
            // Otherwise it finished by itself while the command was in transit.
            return isStopping ? .accepted : .resolved
        }
    }

    /// That run can no longer be stopped: the knob must know immediately.
    private func hideStop(of runId: String, in threadId: String) {
        guard threads[threadId]?.activeRunId == runId else { return }
        stopping[threadId] = runId
        schedulePublication()
    }
}
