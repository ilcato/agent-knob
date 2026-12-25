import AgentKnobCore
import Foundation

/// Where the app keeps the configuration. tools/provision.py follows the same rules.
package enum ConfigLocation {
    private static let folder = URL.applicationSupportDirectory.appending(path: "agent-knob")

    /// The Keychain; for the tests, the file given in `AGENT_KNOB_CONFIG`.
    package static func store(
        environment: [String: String] = ProcessInfo.processInfo.environment, keychain: KeychainStore = KeychainStore()
    ) -> any ConfigStore {
        guard let path = environment["AGENT_KNOB_CONFIG"], !path.isEmpty else { return keychain }
        return FileConfigStore(url: URL(filePath: path))
    }

    /// The app's folder, for what is neither a choice nor a secret. With `AGENT_KNOB_CONFIG` it is the folder
    /// of that file.
    package static func folder(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        guard let path = environment["AGENT_KNOB_CONFIG"], !path.isEmpty else { return folder }
        return URL(filePath: path).deletingLastPathComponent()
    }

    /// The choices made in the menu, which aren't secret. With `AGENT_KNOB_CONFIG` they sit next to that file:
    /// a test must not change those of the installed app.
    package static func preferences(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> UserDefaults {
        guard let path = environment["AGENT_KNOB_CONFIG"], !path.isEmpty else { return .standard }
        return UserDefaults(suiteName: URL(filePath: path).path + ".preferences") ?? .standard
    }
}

/// Which programs the user has connected, among those without credentials. It stays among the app's choices.
package final class ConnectionPreferences: ConnectionMemory, @unchecked Sendable {
    // UserDefaults can be used from any thread.
    private let preferences: UserDefaults

    package init(_ preferences: UserDefaults) { self.preferences = preferences }

    private func key(_ sourceId: String) -> String { "connected.\(sourceId)" }

    package func isConnected(_ sourceId: String) -> Bool {
        preferences.bool(forKey: key(sourceId))
    }

    package func remember(_ sourceId: String, isConnected: Bool) {
        preferences.set(isConnected, forKey: key(sourceId))
    }
}
