/// Follows a request while the user answers it, to know how it really went.
@BridgeActor
final class CodexWatch {
    /// As Codex sent it the last time.
    private(set) var ask: CodexAsk
    /// Codex has sent it again since it was asked to: it is still waiting.
    var isRepeated = false
    /// Somebody answered.
    private(set) var isResolved = false
    /// How the step it refers to ended: completed, failed or declined.
    private(set) var end: String?
    /// That step is making progress.
    private(set) var isRunning = false
    /// The connection went down: nothing more will be known.
    private(set) var isLost = false

    private var waiting: (condition: @BridgeActor (CodexWatch) -> Bool, done: CheckedContinuation<Void, Never>)?

    init(_ ask: CodexAsk) { self.ask = ask }

    func `repeat`(_ ask: CodexAsk) {
        self.ask = ask
        isRepeated = true
        check()
    }

    func resolve() {
        isResolved = true
        check()
    }

    func lose() {
        isLost = true
        check()
    }

    /// What is known of a step before the answer does not tell how it went.
    func progress(of itemId: String, end: String? = nil) {
        guard isResolved, itemId == ask.details.itemId else { return }
        if let end { self.end = end } else { isRunning = true }
        check()
    }

    private func check() {
        guard let waiting, waiting.condition(self) else { return }
        finish()
    }

    private func finish() {
        let done = waiting?.done
        waiting = nil
        done?.resume()
    }

    /// Waits for it to happen, but not beyond that time. Tells whether it happened.
    func wait(within limit: Duration, until condition: @escaping @BridgeActor (CodexWatch) -> Bool) async -> Bool {
        if condition(self) { return true }
        let timeout = Task {
            try? await Task.sleep(for: limit)
            if !Task.isCancelled { finish() }
        }
        await withCheckedContinuation { waiting = (condition, $0) }
        timeout.cancel()
        return condition(self)
    }
}
