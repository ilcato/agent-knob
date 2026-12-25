import Foundation
import NIOCore

/// What the bridge is doing, for whoever shows it. These are codes and numbers: the app chooses the texts.
public struct BridgeStatus: Equatable, Sendable {
    public struct Source: Equatable, Identifiable, Sendable {
        /// What it is and what can be done with it: this is enough for whoever shows it, without recognizing
        /// it by its id.
        public let traits: SourceTraits
        public var state: SourceState

        public var id: String { traits.id }
        public var name: String { traits.name }

        public init(_ traits: SourceTraits, state: SourceState) {
            self.traits = traits
            self.state = state
        }
    }

    public var knobs = 0
    public var sources: [Source] = []
    /// nil if the knob isn't showing current data: the numbers would be old.
    public var agents: AgentCounts?

    public init(sources: [Source] = []) {
        self.sources = sources
    }
}

public struct AgentCounts: Equatable, Sendable {
    public var waiting = 0
    public var running = 0
    public var idle = 0
    public var done = 0
    public var error = 0
}

extension AgentCounts {
    /// Counts like the Dial: an agent that has finished and has already been looked at is idle.
    init(_ threads: [ThreadSummary]) {
        for thread in threads {
            switch thread.status {
            case .waiting: waiting += 1
            case .running: running += 1
            case .error: error += 1
            case .done where thread.unread == true: done += 1
            case .done, .idle: idle += 1
            }
        }
    }
}

public enum BridgeError: Error {
    /// Maybe there is another bridge running.
    case portInUse(Int)
}

/// The bridge: reads the agents from the sources and keeps the knob up to date.
@BridgeActor
public final class KnobBridge: HubListener {
    public nonisolated static let defaultPort = 8787

    private let store: any ConfigStore
    private let port: Int
    private let name: String
    private let sources: [any AgentSource]
    private let log: Log
    let hub: Hub
    private var status = BridgeStatus()
    private var onStatus: (@Sendable (BridgeStatus) -> Void)?
    private let onAnswer: @Sendable (AnswerRecord) -> Void

    /// - Parameters:
    ///   - name: the name of the bridge shown by the knob.
    ///   - sources: the programs the user can connect, in the order to show them in.
    ///   - onAnswer: receives every answer and every stop from the knob with its outcome, to keep track of
    ///     them.
    public init(
        store: any ConfigStore, port: Int = KnobBridge.defaultPort, name: String = ComputerName.local,
        sources: [any AgentSource], log: @escaping Log,
        onAnswer: @escaping @Sendable (AnswerRecord) -> Void = { _ in }
    ) {
        self.store = store
        self.port = port
        self.name = name
        self.sources = sources
        hub = Hub(sources: sources.map(\.traits))
        self.log = log
        self.onAnswer = onAnswer
    }

    /// Keeps the bridge running until the task is canceled, then frees the port.
    ///
    /// - Parameter onStatus: the status, at the beginning and at every change, in order.
    public func run(onStatus: @escaping @Sendable (BridgeStatus) -> Void = { _ in }) async throws {
        let server: KnobServer
        let desk = AnswerDesk(
            hub: hub,
            source: { [sources] id in sources.first { $0.id == id } as? any AnsweringSource },
            onAnswer: onAnswer)
        do {
            server = try await KnobServer(
                hub: hub, key: store.knobKey(), currentKey: { [store] in store.currentKnobKey() },
                port: port, name: name, log: log, onKnobs: { [weak self] in self?.change(\.knobs, to: $0) },
                onCommand: { desk.receive($0, from: $1) })
        } catch let error as IOError where error.errnoCode == EADDRINUSE {
            log("Port \(port) is already in use: maybe another bridge is running.")
            throw BridgeError.portInUse(port)
        }
        log("agent-knob bridge listening on port \(server.port) (\(name).local)")
        self.onStatus = onStatus
        defer {
            self.onStatus = nil
            hub.removeListeners()
        }
        hub.listen(server)
        hub.listen(self)
        status.sources = sources.map { .init($0.traits, state: .connecting) }
        onStatus(status)

        try await withThrowingTaskGroup { group in
            for source in sources {
                group.addTask { await source.run(reportingTo: self.reporter(for: source.id)) }
            }
            defer { group.cancelAll() }
            try await server.run()
        }
    }

    /// Connects a program. `code` is needed only if `SourceTraits.connection` asks for it, and never ends up
    /// in the log.
    public func connect(_ sourceId: String, with code: String? = nil) async -> ConnectionProblem? {
        guard let source = sources.first(where: { $0.id == sourceId }) as? any ConnectableSource else { return .failed }
        do {
            try await source.connect(with: code)
            log("The user connected \(source.name)")
            return nil
        } catch {
            log("\(source.name) not connected: \(error.message)")
            return error.problem
        }
    }

    /// What `connect` would add to that program's settings; nil if nothing.
    public nonisolated func settingsChange(of sourceId: String) -> SettingsChange? {
        (sources.first { $0.id == sourceId } as? any ConnectableSource)?.settingsChange
    }

    /// Disconnects a program, and forgets what was needed to connect it.
    public func disconnect(_ sourceId: String) throws {
        guard let source = sources.first(where: { $0.id == sourceId }) as? any ConnectableSource else { return }
        try source.disconnect()
        log("The user disconnected \(source.name)")
    }

    // MARK: Status

    private func reporter(for id: String) -> SourceReporter {
        SourceReporter { [weak self] state in
            self?.change(source: id, to: state)
        } agents: { [weak self] state, threads, waiting in
            self?.hub.update(id, state: state, threads: threads, waiting: waiting)
        }
    }

    private func change(source id: String, to state: SourceState) {
        guard let index = status.sources.firstIndex(where: { $0.id == id }) else { return }
        change(\.sources[index].state, to: state)
        switch state {
        case .notConnected, .notRunning, .offline, .incompatible, .revoked, .incomplete: hub.setState(state, of: id)
        // Until it is known how it went, what was known before is still valid.
        case .connecting: break
        // The knob finds out with the first data: before that it would see the old data as current.
        case .online, .demo: break
        }
    }

    private func change<Value>(_ field: WritableKeyPath<BridgeStatus, Value>, to value: Value) {
        let previous = status
        status[keyPath: field] = value
        let isLive = hub.state.source == .online || hub.state.source == .demo
        status.agents = isLive ? AgentCounts(hub.state.threads) : nil
        // A working agent changes its texts all the time, and they aren't needed here.
        if status != previous { onStatus?(status) }
    }

    func stateChanged(_ state: KnobState) {
        change(\.knobs, to: status.knobs)
    }

    func alert(_ alert: KnobAlert) -> Bool { false }
}
