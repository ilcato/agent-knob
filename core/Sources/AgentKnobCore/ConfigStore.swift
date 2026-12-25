import Foundation
import Synchronization

/// Where the bridge keeps the knob key and the credentials of the sources. They are separate items:
/// saving one never touches the other, not even if it has changed in the meantime.
public protocol ConfigStore: Sendable {
    /// The knob key; if there isn't one yet, it creates it.
    func knobKey() throws -> String
    /// The key that is valid now, for the bridge already running. It creates nothing: nil if it can't
    /// be read, and then the last known key is still valid.
    func currentKnobKey() -> String?
    /// Creates a new key: the old one stops being valid for the bridge already running too.
    func replaceKnobKey() throws
    /// nil if the bridge isn't connected to T3.
    func credentials() throws -> T3Credentials?
    /// Saves a new connection, in place of the previous one.
    func save(_ credentials: T3Credentials) throws
    /// Changes the saved credentials, only if they haven't been removed or replaced in the meantime: false
    /// if they have.
    func replace(_ current: T3Credentials, with renewed: T3Credentials) throws -> Bool
    func removeCredentials() throws
}

/// TLS-PSK key: 32 ASCII characters used as they are. The firmware doesn't accept longer ones.
public enum KnobKey {
    /// 192 random bits.
    public static func random() -> String {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<24).map { _ in UInt8.random(in: .min ... .max, using: &generator) }).base64URL
    }

    public static func isValid(_ key: String) -> Bool { key.utf8.count == 32 }
}

public struct T3Credentials: Codable, Equatable, Sendable {
    /// P-256 private key in JWK format, to which T3 binds the session (DPoP).
    public struct PrivateKey: Codable, Equatable, Sendable {
        var kty: String
        var crv: String
        var x: String
        var y: String
        var d: String
    }

    public var url: String
    /// Identity of the server: used to notice whether another T3 is responding at the address.
    public var environmentId: String
    public var privateKey: PrivateKey
    public var accessToken: String
    /// Epoch milliseconds. An expired token can still be renewed within 30 days.
    public var expiresAt: Double
    /// The permissions granted by T3. Without them the credentials count as incomplete.
    public var scopes: [String]?
}

/// The configuration in a file readable only by the user: for the tests, and for the bridge without the app.
public final class FileConfigStore: ConfigStore {
    private struct Contents: Codable {
        var knobPsk: String?
        var t3: T3Credentials?
    }

    public let url: URL
    /// The last content read or written. The lock also covers access to the file.
    private let last = Mutex(Contents())

    public init(url: URL) {
        self.url = url
    }

    public func knobKey() throws -> String {
        try last.withLock { last in
            last = try read() ?? Contents()
            if let key = last.knobPsk, KnobKey.isValid(key) { return key }
            let key = KnobKey.random()
            last.knobPsk = key
            try write(last)
            return key
        }
    }

    public func currentKnobKey() -> String? {
        last.withLock { _ in
            guard let key = (try? read())??.knobPsk, KnobKey.isValid(key) else { return nil }
            return key
        }
    }

    public func replaceKnobKey() throws {
        try update { $0.knobPsk = KnobKey.random() }
    }

    public func credentials() throws -> T3Credentials? { try contents().t3 }

    private func contents() throws -> Contents {
        try last.withLock { last in
            if let contents = try read() { last = contents }
            return last
        }
    }

    public func save(_ credentials: T3Credentials) throws {
        try update { $0.t3 = credentials }
    }

    public func replace(_ current: T3Credentials, with renewed: T3Credentials) throws -> Bool {
        try last.withLock { last in
            if let contents = try read() { last = contents }
            guard last.t3?.accessToken == current.accessToken else { return false }
            last.t3 = renewed
            try write(last)
            return true
        }
    }

    public func removeCredentials() throws {
        try update { $0.t3 = nil }
    }

    /// Changes only a part of what is written in the file right now.
    private func update(_ change: (inout Contents) -> Void) throws {
        try last.withLock { last in
            if let contents = try read() { last = contents }
            change(&last)
            try write(last)
        }
    }

    /// nil if the file isn't there.
    private func read() throws -> Contents? {
        do {
            return try JSONDecoder().decode(Contents.self, from: Data(contentsOf: url))
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    /// Atomic write: an interruption halfway must not lose the pairing.
    private func write(_ contents: Contents) throws {
        let files = FileManager.default
        try files.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        // The file is created private from the start: changing its permissions afterwards would leave an
        // instant in which to read it.
        let temporary = url.appendingPathExtension("tmp")
        try? files.removeItem(at: temporary)
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try file.write(contentsOf: encoder.encode(contents))
        try file.close()
        guard rename(temporary.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
    }

    init?(base64URL text: String) {
        let base64 = text.replacing("-", with: "+").replacing("_", with: "/")
        self.init(base64Encoded: base64 + String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4))
    }
}
