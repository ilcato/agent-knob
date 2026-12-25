import NIOSSL

/// Encryption of the connection with the knob: TLS 1.2 with a pre-shared key (PSK), without
/// certificates. The handshake succeeds only if the two sides have the same key: this way each one
/// recognizes the other and the key never travels.
///
/// The same choices are in firmware/main/bridge_client.c; the reasons are in docs/protocol.md.
enum KnobTLS {
    /// It travels unencrypted in the handshake: it says which key to use, it isn't a secret.
    static let identity = "agent-knob"

    /// A single suite, TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256. The ECDHE exchange makes
    /// traffic already recorded unreadable even for whoever gets hold of the key later. Don't add
    /// suites without PSK: they would let any bridge in.
    static var configuration: TLSConfiguration {
        var tls = TLSConfiguration.makePreSharedKeyConfiguration()
        tls.minimumTLSVersion = .tlsv12
        tls.maximumTLSVersion = .tlsv12
        tls.cipherSuiteValues = [NIOTLSCipher(rawValue: 0xCCAC)]
        // A knob that is off doesn't respond to the closing: no use waiting for it for long.
        tls.shutdownTimeout = .seconds(1)
        return tls
    }

    /// A new one is needed for every connection. NIOSSL doesn't allow disabling session tickets
    /// with TLS 1.2: with a shared context, whoever has connected once could resume the session
    /// without the key, even after it has been replaced. Tickets are valid only for the context
    /// that issued them, and creating one costs a few tens of microseconds.
    static func serverContext(key: String) throws -> NIOSSLContext {
        var tls = configuration
        tls.pskServerProvider = { request in
            guard request.clientIdentity == identity else { throw UnknownIdentity() }
            return PSKServerIdentityResponse(key: NIOSSLSecureBytes(key.utf8))
        }
        return try NIOSSLContext(configuration: tls)
    }

    private struct UnknownIdentity: Error {}

    /// Why the handshake didn't succeed, for the log.
    static func problem(_ error: any Error) -> String {
        let text = String(describing: error)
        if text.contains("BAD_RECORD_MAC") || text.contains("DECRYPTION_FAILED") { return "wrong key" }
        if text.contains("HTTP_REQUEST") { return "unencrypted connection" }
        if text.contains("NO_SHARED_CIPHER") || text.contains("UNSUPPORTED_PROTOCOL") {
            return "it doesn't use the knob key"
        }
        return "handshake interrupted"
    }
}
