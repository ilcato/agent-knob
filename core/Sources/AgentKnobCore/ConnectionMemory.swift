import Synchronization

/// Which programs the user has connected, among those that have no credentials: for the others the
/// credentials say it, and they are in `ConfigStore`.
public protocol ConnectionMemory: Sendable {
    func isConnected(_ sourceId: String) -> Bool
    func remember(_ sourceId: String, isConnected: Bool)
}

/// A choice that is valid as long as the bridge is running.
public final class TemporaryConnections: ConnectionMemory {
    private let ids: Mutex<Set<String>>

    public init(_ ids: Set<String> = []) {
        self.ids = Mutex(ids)
    }

    public func isConnected(_ sourceId: String) -> Bool {
        ids.withLock { $0.contains(sourceId) }
    }

    public func remember(_ sourceId: String, isConnected: Bool) {
        ids.withLock { ids in
            if isConnected { ids.insert(sourceId) } else { ids.remove(sourceId) }
        }
    }
}
