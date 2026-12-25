import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// The connection to T3. There is only one: two that renew the same credential would take it away from each
/// other.
@BridgeActor
enum T3Link {
    private static let renewalInterval = Duration.seconds(12 * 60 * 60)

    /// Checks that the T3 responding is the one of the pairing, renews the token if needed and connects.
    static func open(
        _ credentials: T3Credentials, in store: any ConfigStore
    ) async throws -> (rpc: T3Rpc, descriptor: T3Descriptor) {
        // Before anything else, even if T3 is off: retrying wouldn't change anything.
        try assertComplete(credentials)
        let descriptor = try await T3Auth.descriptor(of: credentials.url)
        try T3Auth.assertCompatible(descriptor)
        guard descriptor.environmentId == credentials.environmentId else {
            throw T3Error.pairingRequired("Another T3 server is responding at \(credentials.url)")
        }
        var credentials = credentials
        if let renewed = try await T3Auth.renew(credentials) {
            guard try store.replace(credentials, with: renewed) else { throw CancellationError() }
            credentials = renewed
            try assertComplete(credentials)
        }
        return (T3Rpc(try await WebSocketConnection.open(T3Auth.webSocketURL(for: credentials))), descriptor)
    }

    private static func assertComplete(_ credentials: T3Credentials) throws {
        let missing = credentials.missingPermissions
        guard missing.isEmpty else {
            throw T3Error.missingPermission("The connection with T3 is missing \(T3Permission.list(missing))")
        }
    }

    /// Keeps the token valid as long as the connection is open.
    static func renewPeriodically(in store: any ConfigStore, log: Log) async throws -> Never {
        while true {
            try await Task.sleep(for: renewalInterval)
            do {
                if let current = try store.credentials(),
                    let renewed = try await T3Auth.renew(current, force: true)
                {
                    _ = try store.replace(current, with: renewed)
                }
            } catch {
                log("T3: token not renewed: \(describe(error))")
            }
        }
    }

    /// An error for the log, without secrets.
    static func describe(_ error: any Error) -> String {
        switch error {
        case let error as T3Error: error.description
        case let error as WebSocketConnection.OpenError: error.description
        case let error as URLError where error.code == .timedOut: "no response in time"
        case is URLError: "it is not responding"
        case is DecodingError: "it sent data that the bridge doesn't recognize"
        default: "connection interrupted (\(type(of: error)))"
        }
    }
}

extension ConfigStore {
    /// Waits for a pairing to save credentials different from these.
    func newCredentials(insteadOf rejected: String?) async throws {
        while true {
            try await Task.sleep(for: .seconds(1))
            if let token = try? credentials()?.accessToken, token != rejected { return }
        }
    }
}
