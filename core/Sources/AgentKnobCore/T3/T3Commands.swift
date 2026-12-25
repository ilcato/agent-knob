import Foundation

/// The only two commands the bridge sends to T3. They are sent after a confirmation by the user on the
/// knob, only once: the bridge never resends one by itself.
enum T3Commands {
    /// A command from packages/contracts/src/orchestrationV2.ts (v0.1.17). T3 executes it only once for
    /// each `commandId`. There is a new one for every confirmation by the user.
    protocol Command: Encodable, Sendable {
        var commandId: String { get }
    }

    struct Respond: Command {
        let type = "runtime-request.respond"
        let commandId = UUID().uuidString.lowercased()
        let threadId: String
        let requestId: String
        var decision: String?
        var answers: [String: KnobAnswer.Selection]?
    }

    /// Stops a precise run: if another one has begun in the meantime, T3 doesn't touch it.
    struct Interrupt: Command {
        let type = "run.interrupt"
        let commandId = UUID().uuidString.lowercased()
        let threadId: String
        let runId: String
        /// Like T3's Stop button: the queued messages stay on hold. Without it, the next one would
        /// start immediately and the agent wouldn't really stop.
        let holdQueue = true
    }

    private struct Receipt: Decodable, Sendable { let sequence: Int? }

    enum Delivery {
        case accepted
        /// T3 responded with an error.
        case refused
        case notSent
        /// T3 no longer grants that permission.
        case notAllowed
        /// It was sent, but the connection dropped before the response.
        case unknown
    }

    /// Sends a command, only once.
    @BridgeActor
    static func send(_ command: some Command, through rpc: T3Rpc, log: Log) async -> Delivery {
        do {
            _ = try await rpc.call("orchestration.dispatchCommand", command, returning: Receipt.self)
            return .accepted
        } catch is T3NotSent {
            return .notSent
        } catch T3Error.missingPermission {
            return .notAllowed
        } catch T3Error.failed(let tag, _) {
            // T3's text can contain that of the question.
            log("T3 rejected a confirmation from the knob: \(tag)")
            return .refused
        } catch {
            // If in doubt, T3 may have executed it.
            return .unknown
        }
    }
}
