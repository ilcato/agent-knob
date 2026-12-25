import AgentKnobCore
import ClaudeHook
import Foundation
import Observation

/// Keeps the bridge running, follows its state and restarts it if it stops.
@MainActor @Observable
package final class Bridge {
    package enum Problem: Equatable {
        case stopped
        case portInUse(Int)
        /// macOS didn't give access to the Keychain.
        case keychain
    }

    /// How far along is what the user is doing in the connection window.
    package enum Connecting: Equatable {
        case idle, working, done
        case failed(ConnectionProblem)
    }

    /// nil until the bridge is running.
    package private(set) var status: BridgeStatus?
    /// Why the bridge isn't running. It stays until the first state received after the restart.
    package private(set) var problem: Problem?
    package private(set) var connecting = Connecting.idle
    /// The program chosen in the connection window.
    package private(set) var connectingTo: SourceTraits?

    private static let maximumDelay = 30.0
    /// After this time another shutdown no longer counts as a continuation of the previous one.
    private static let stableAfter = Duration.seconds(60)

    @ObservationIgnored private let demo: Bool
    @ObservationIgnored private let connections = ConnectionPreferences(ConfigLocation.preferences())
    @ObservationIgnored private let log = BridgeLog()
    @ObservationIgnored private let history = BridgeLog("answers")
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var core: KnobBridge?
    @ObservationIgnored private var connectingTask: Task<Void, Never>?
    @ObservationIgnored private var store: (any ConfigStore)?
    /// Without windows macOS would slow down the app, and the bridge with it.
    @ObservationIgnored private let activity = ProcessInfo.processInfo.beginActivity(
        options: .userInitiatedAllowingIdleSystemSleep, reason: "agent-knob bridge")

    package init(demo: Bool) {
        self.demo = demo
    }

    /// A bridge that isn't running and shows a state, for the tests.
    package init(showing status: BridgeStatus) {
        demo = true
        self.status = status
    }

    /// What was answered from the knob; nil if it never happened.
    package var answerHistory: URL? { history.exists ? history.url : nil }

    /// The log, ready to open.
    package func preparedLog() -> URL {
        log.prepare()
        return log.url
    }

    /// A program that the user hasn't connected, or that is closed, isn't something missing.
    package var isFullyConnected: Bool {
        guard let status else { return false }
        return status.knobs > 0
            && status.sources.allSatisfy { [.online, .demo, .notConnected, .notRunning].contains($0.state) }
    }

    package var needsAttention: Bool {
        guard problem == nil else { return true }
        guard let sources = status?.sources else { return false }
        return sources.contains { [.revoked, .incomplete, .incompatible].contains($0.state) }
            // Without any program the knob has nothing to show.
            || !sources.isEmpty && sources.allSatisfy { $0.state == .notConnected }
    }

    /// What gets added to the settings of the program chosen in the window; nil if nothing.
    package var settingsChange: SettingsChange? { connectingTo.flatMap { core?.settingsChange(of: $0.id) } }

    /// The program chosen in the connection window, as it is now.
    package var connectingState: SourceState? {
        status?.sources.first { $0.id == connectingTo?.id }?.state
    }

    // MARK: Starting

    /// Starts the bridge, or restarts it right away if it was waiting to do so.
    package func start() {
        guard status == nil else { return }
        let previous = running
        previous?.cancel()
        running = Task {
            await previous?.value
            await keepRunning()
        }
    }

    package func stop() {
        running?.cancel()
    }

    /// Waits until the stopped bridge has freed the port.
    package func waitUntilStopped() async {
        await running?.value
    }

    private func keepRunning() async {
        var delay = 1.0
        while !Task.isCancelled {
            let startedAt = ContinuousClock.now
            let failure = await runOnce()
            status = nil
            core = nil
            if connecting == .working { connecting = .failed(.failed) }
            guard !Task.isCancelled else { return }
            switch failure {
            case BridgeError.portInUse(let port):
                problem = .portInUse(port)
            case is KeychainStore.Failure:
                // Retrying on our own would mean asking for the permission over and over.
                problem = .keychain
                log.write("App: \(failure). The bridge stays off.")
                return
            default:
                problem = .stopped
                log.write("App: the bridge stopped: \(failure)")
            }
            if ContinuousClock.now - startedAt > Self.stableAfter { delay = 1 }
            log.write("App: restarting the bridge in \(Int(delay)) s")
            try? await Task.sleep(for: .seconds(delay))
            delay = min(delay * 2, Self.maximumDelay)
        }
    }

    /// A bridge from start to finish. Returns why it stopped.
    private func runOnce() async -> any Error {
        let environment = ProcessInfo.processInfo.environment
        let log = log
        let write: Log = { log.write($0) }
        let store = ConfigLocation.store()
        self.store = store
        let sources: [any AgentSource] =
            if demo {
                [DemoSource(interval: .seconds(environment["KNOB_DEMO_SECONDS"].flatMap(Double.init) ?? 8))]
            } else {
                [
                    T3Source(store: store, url: environment["T3_URL"] ?? T3Source.defaultURL, log: write),
                    CodexSource(connections: connections, log: write),
                    ClaudeSource(
                        hook: Bundle.main.bundleURL.appending(path: "Contents/Helpers/\(ClaudeHook.programName)").path,
                        socket: ConfigLocation.folder().appending(path: "claude/hook.sock").path,
                        connections: connections, log: write),
                ]
            }
        let core = await KnobBridge(
            store: store, port: environment["KNOB_PORT"].flatMap(Int.init) ?? KnobBridge.defaultPort,
            sources: sources, log: write,
            onAnswer: { [history] in history.write(Self.line(for: $0)) })
        self.core = core

        let (states, continuation) = AsyncStream<BridgeStatus>.makeStream()
        let follower = Task {
            for await state in states {
                status = state
                problem = nil
            }
        }
        var failure: any Error = CancellationError()
        do {
            try await core.run { continuation.yield($0) }
        } catch {
            failure = error
        }
        continuation.finish()
        await follower.value
        return failure
    }

    // MARK: Commands

    /// Prepares the connection window for a program.
    package func prepare(for source: SourceTraits) {
        // There is only one window: whatever was being connected before is as good as canceled.
        cancelConnecting()
        connectingTo = source
        connecting = .idle
    }

    /// Connects the program chosen in the window. `code` is needed if the program asks for it.
    package func connect(with code: String? = nil) {
        guard let source = connectingTo, connecting != .working else { return }
        connecting = .working
        connectingTask = Task {
            guard let core else { return connecting = .failed(.failed) }
            let problem = await core.connect(source.id, with: code)
            if !Task.isCancelled { connecting = problem.map { .failed($0) } ?? .done }
        }
    }

    /// The user closed the window: what they were connecting must no longer be connected.
    package func cancelConnecting() {
        connectingTask?.cancel()
        connectingTask = nil
        if connecting == .working { connecting = .idle }
    }

    /// Disconnects a program and forgets what was needed to connect it.
    package func disconnect(_ source: BridgeStatus.Source) async throws {
        guard let core else { throw Stopped() }
        try await core.disconnect(source.id)
    }

    /// The bridge stopped just now: what was asked for hasn't been done.
    private struct Stopped: Error, CustomStringConvertible {
        var description: String { tr("bridge.stopped") }
    }

    /// A line of the answer log: type of request, decision and outcome, never the text.
    package nonisolated static func line(for record: AnswerRecord) -> String {
        "\(record.source ?? "-") \(record.kind) \(record.decision ?? "-"): \(record.outcome.rawValue)"
    }

    /// Creates a new key. Within 15 seconds the bridge disconnects the knobs that use the old one.
    package func replaceKnobKey() throws {
        try store?.replaceKnobKey()
        log.write("App: knob key replaced")
    }
}
