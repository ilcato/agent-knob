import AgentKnobCore
import Foundation
import Security
import Synchronization

/// Knob key and T3 connection in the Keychain, in separate items. That way tools/provision.py can
/// read the first one without seeing the others.
///
/// macOS lets only this app read the items; for other programs, such as `security`, it asks the
/// user for permission first. It recognizes the app by its signature: with the local one, which changes at
/// every build, it asks for the app too after every update.
package final class KeychainStore: ConfigStore {
    package struct Failure: Error, CustomStringConvertible {
        let status: OSStatus
        package var description: String {
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? ""
            return "Keychain: \(reason) (\(status))"
        }
    }

    /// The same names are in tools/provision.py.
    package static let service = "agent-knob"
    package enum Account: String {
        case knobKey = "knob-key"
        case t3

        /// The name shown by Keychain Access.
        var label: String {
            switch self {
            case .knobKey: "Agent Knob: knob key"
            case .t3: "Agent Knob: T3 Code pairing"
            }
        }
    }

    private struct Contents {
        var knobKey: String?
        var t3: T3Credentials?
    }

    /// nil until it's read. After that it only changes from here: reading again would mean risking another
    /// permission prompt every time.
    private let contents = Mutex<Contents?>(nil)
    /// A Keychain other than the user's, for the tests.
    private let keychain: Keychain

    package struct Keychain: @unchecked Sendable {
        // SecKeychain can be used from any thread.
        let reference: SecKeychain?
        package init(_ reference: SecKeychain? = nil) { self.reference = reference }
    }

    package init(keychain: Keychain = Keychain()) {
        self.keychain = keychain
    }

    // MARK: ConfigStore

    package func knobKey() throws -> String {
        try update { contents in
            if let key = contents.knobKey, KnobKey.isValid(key) { return key }
            let key = KnobKey.random()
            try write(Data(key.utf8), to: .knobKey)
            contents.knobKey = key
            return key
        }
    }

    package func currentKnobKey() -> String? {
        contents.withLock { $0?.knobKey }
    }

    package func replaceKnobKey() throws {
        try update { contents in
            let key = KnobKey.random()
            try write(Data(key.utf8), to: .knobKey)
            contents.knobKey = key
        }
    }

    package func credentials() throws -> T3Credentials? { try update { $0.t3 } }

    package func replace(_ current: T3Credentials, with renewed: T3Credentials) throws -> Bool {
        try update { contents in
            guard contents.t3?.accessToken == current.accessToken else { return false }
            try write(renewed, to: .t3)
            contents.t3 = renewed
            return true
        }
    }

    package func save(_ credentials: T3Credentials) throws {
        try update { contents in
            try write(credentials, to: .t3)
            contents.t3 = credentials
        }
    }

    package func removeCredentials() throws {
        try update { contents in
            try delete(.t3)
            contents.t3 = nil
        }
    }

    // MARK: Items

    /// Reads everything the first time: if a permission is missing it's known right away, and only once.
    private func update<Value>(_ body: (inout Contents) throws -> Value) throws -> Value {
        try contents.withLock { stored in
            var contents =
                try stored
                ?? Contents(
                    knobKey: read(.knobKey).map { String(decoding: $0, as: UTF8.self) },
                    t3: credentials(in: .t3))
            stored = contents
            defer { stored = contents }
            return try body(&contents)
        }
    }

    private func query(_ account: Account) -> [CFString: Any] {
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.service,
            kSecAttrAccount: account.rawValue,
        ]
        if let reference = keychain.reference { query[kSecMatchSearchList] = [reference] as CFArray }
        return query
    }

    private func credentials(in account: Account) throws -> T3Credentials? {
        try read(account).map { try JSONDecoder().decode(T3Credentials.self, from: $0) }
    }

    /// nil if the item doesn't exist.
    private func read(_ account: Account) throws -> Data? {
        var query = query(account)
        query[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Failure(status: status) }
        return data
    }

    private func write(_ credentials: T3Credentials, to account: Account) throws {
        try write(try JSONEncoder().encode(credentials), to: account)
    }

    /// It's fine even if the item doesn't exist.
    private func delete(_ account: Account) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }

    private func write(_ data: Data, to account: Account) throws {
        var status = SecItemUpdate(query(account) as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query(account)
            item[kSecMatchSearchList] = nil
            item[kSecUseKeychain] = keychain.reference
            item[kSecAttrLabel] = account.label
            item[kSecValueData] = data
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }
}
