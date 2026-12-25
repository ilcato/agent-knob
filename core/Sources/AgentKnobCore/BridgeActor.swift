/// All the state of the bridge lives here: one message at a time, in order of arrival.
@globalActor
public actor BridgeActor {
    public static let shared = BridgeActor()
}

/// Receives a log line, which never contains codes, tokens or keys.
public typealias Log = @Sendable (String) -> Void
