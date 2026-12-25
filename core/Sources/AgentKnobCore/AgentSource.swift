/// A program the bridge reads agents from, such as T3 Code. To add one, another type that conforms
/// to this protocol is enough: `Hub` does the merging of the states.
@BridgeActor
public protocol AgentSource: AnyObject, Sendable {
    nonisolated var traits: SourceTraits { get }
    /// Follows the program until the task is canceled, reconnecting by itself.
    func run(reportingTo reporter: SourceReporter) async
}

extension AgentSource {
    public nonisolated var id: String { traits.id }
    public nonisolated var name: String { traits.name }
}

/// What sets one program apart from the others. The source declares it: whoever merges or shows the
/// states of the sources must not recognize a source by its id.
public struct SourceTraits: Equatable, Sendable {
    /// How it is connected.
    public enum Connection: Sendable {
        /// With a single-use code, created in the program.
        case code
        /// Through its socket on this computer: nothing is needed but the user's choice.
        case localSocket
        /// By adding something to the program's settings: the user must first see what. See
        /// `ConnectableSource.settingsChange`.
        case settings
    }

    public let id: String
    /// Name of the product, to be shown as is.
    public let name: String
    /// The one to put next to its agents, where there is little room.
    public let shortName: String
    /// nil if there is nothing to connect, as with the fake data.
    public let connection: Connection?
    /// It can be answered from the knob. Otherwise you can only look, because the program has no way to do it.
    public let isControllable: Bool
    /// An agent can be stopped from the knob.
    public let canStop: Bool

    /// - Parameter canStop: if missing, a program that can receive an answer can be stopped.
    public init(
        id: String, name: String, shortName: String? = nil, connection: Connection? = nil,
        isControllable: Bool = false, canStop: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.shortName = shortName ?? name
        self.connection = connection
        self.isControllable = isControllable
        self.canStop = isControllable && canStop ?? true
    }
}

/// What connecting a program adds to its settings.
public struct SettingsChange: Equatable, Sendable {
    /// The file.
    public let path: String
    /// The lines that are added, to be shown as they are.
    public let text: String
}

/// A program that the user connects and disconnects. The path is the same for all of them: only what is
/// needed to connect changes, and that is in `SourceTraits.connection`.
public protocol ConnectableSource: AgentSource {
    /// Connects the program, from now on and at the next launches.
    func connect(with code: String?) async throws(ConnectionError)
    /// Closes the connection and forgets what was needed to open it. Its agents disappear immediately.
    func disconnect() throws
    /// What `connect` would add to the program's settings, if `SourceTraits.connection` is `settings`.
    /// `disconnect` removes it.
    nonisolated var settingsChange: SettingsChange? { get }
}

extension ConnectableSource {
    public nonisolated var settingsChange: SettingsChange? { nil }
}

/// A source that can also be sent answers and whose agents can be stopped.
public protocol AnsweringSource: ConnectableSource {
    /// Forwards an answer already checked against the state sent to the knob. It sends it only once.
    func respond(to answer: KnobAnswer) async -> AnswerOutcome
    /// Stops an agent, with the same rules. It applies to the run indicated, not to one that began later.
    /// It doesn't arrive if `SourceTraits.canStop` is false.
    func stop(_ stop: KnobStop) async -> AnswerOutcome
    /// Publishes the most recent state right away, if one is waiting.
    func publishNow()
}

/// How an answer, or a stop, went.
public enum AnswerOutcome: String, Sendable {
    /// The program has accepted it.
    case accepted
    /// The request had already been resolved elsewhere; the run had already finished, or was already being
    /// stopped.
    case resolved
    /// The request, or the run, is no longer the one the user saw.
    case changed
    /// This request can't be answered from the knob, or the agent can't be stopped from there.
    case readOnly = "read_only"
    /// The program can't be reached: nothing got to it.
    case offline
    /// The program rejected it, or the answer wasn't valid.
    case error
    /// It was sent but nobody knows how it went: the knob is told nothing, so as not to invent an outcome.
    case unconfirmed
}

public enum SourceState: String, Sendable {
    /// The user hasn't connected it, or has disconnected it.
    case notConnected
    case connecting, online
    /// It should respond and it doesn't. Its agents may still be there.
    case offline
    /// The program isn't running, and that is fine: without it, its agents aren't there either.
    case notRunning
    /// It responds, but with a version the bridge doesn't know.
    case incompatible
    /// It no longer recognizes the bridge: it must be connected again.
    case revoked
    /// The bridge doesn't have all the permissions it needs: it must be connected again. It doesn't work
    /// halfway.
    case incomplete
    case demo
}

/// Why the connection didn't succeed: whoever shows the error chooses the text for the user.
public enum ConnectionProblem: Equatable, Sendable {
    /// It is neither a code nor a pairing link.
    case invalid
    /// The code is wrong, already used or expired.
    case rejected
    /// The program isn't responding.
    case unreachable
    /// The program uses a different version of the protocol.
    case incompatible
    /// The program isn't installed, or the bridge can't find it.
    case notInstalled
    /// The program's settings can't be read or written. They are still as they were.
    case settings
    /// In the program's settings, what the bridge needs is turned off.
    case settingsDisabled
    /// The code doesn't give all the permissions needed: here are the missing ones, with the
    /// program's internal names. With `leavesClient`, a useless access was left there, to be deleted.
    case missingPermissions([String], leavesClient: Bool)
    case failed
}

public struct ConnectionError: Error {
    public let problem: ConnectionProblem
    /// For the log.
    public let message: String

    public init(_ problem: ConnectionProblem, _ message: String) {
        self.problem = problem
        self.message = message
    }
}

/// With this a source reports what is happening.
@BridgeActor
public struct SourceReporter: Sendable {
    let state: @BridgeActor (SourceState) -> Void
    let agents: @BridgeActor (SourceState, [ThreadSummary], [WaitingItem]) -> Void

    /// The connection with the program has changed. The agents stay the last ones known.
    public func changed(to state: SourceState) { self.state(state) }

    /// The complete list of agents and requests, in place of the previous one. `state` is `online`, or
    /// `demo`.
    public func publish(_ state: SourceState, threads: [ThreadSummary], waiting: [WaitingItem]) {
        agents(state, threads, waiting)
    }
}
