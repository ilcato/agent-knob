/// What a source is doing: it follows its program, or it waits for the user to connect it. When the
/// user changes their mind, what is in progress is interrupted, and the decision is made from
/// scratch.
@BridgeActor
final class Phases {
    private var current: Task<Void, Never>?

    nonisolated init() {}

    /// Repeats `body` until the task is canceled. `body` must end as soon as its own task is canceled.
    func run(_ body: @escaping @BridgeActor () async -> Void) async {
        while !Task.isCancelled {
            let phase = Task { await body() }
            current = phase
            await withTaskCancellationHandler { await phase.value } onCancel: { phase.cancel() }
        }
    }

    func restart() { current?.cancel() }

    /// Until the user's next choice.
    static func rest() async {
        while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
    }
}
