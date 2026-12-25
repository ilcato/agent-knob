import Crypto
import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

enum T3Error: Error, CustomStringConvertible {
    /// The credentials are no longer valid: a new pairing is needed.
    case pairingRequired(String)
    /// T3 uses a version of the protocol that the bridge doesn't know.
    case incompatible(String)
    /// The access is valid but isn't enough for what was asked.
    case missingPermission(String)
    /// The code doesn't give all the permissions needed. With `leavesClient`, T3 has already created the
    /// access.
    case incompletePairing([T3Permission], leavesClient: Bool)
    /// T3 responded to an RPC with an error. The text can contain that of a question.
    case failed(tag: String, String)
    case unexpected(String)

    var description: String {
        switch self {
        case .pairingRequired(let text), .incompatible(let text), .missingPermission(let text), .unexpected(let text):
            text
        case .incompletePairing(let missing, _): "the code doesn't give \(T3Permission.list(missing))"
        case .failed(let tag, _): "error \(tag)"
        }
    }
}

extension ConnectionError {
    init(_ error: any Error) {
        switch error {
        case T3Error.pairingRequired(let message): self.init(.rejected, message)
        case T3Error.incompatible(let message): self.init(.incompatible, message)
        case T3Error.incompletePairing(let missing, let leavesClient):
            self.init(
                .missingPermissions(missing.map(\.rawValue), leavesClient: leavesClient), "\(error)")
        case let error as T3Error: self.init(.failed, error.description)
        case is URLError: self.init(.unreachable, "T3 is not responding")
        default: self.init(.failed, "credentials not saved: \(error)")
        }
    }
}

/// The T3 permissions the bridge needs: all of them, or the connection isn't valid.
enum T3Permission: String, CaseIterable, Sendable {
    /// Seeing the agents and their requests.
    case read = "orchestration:read"
    /// Answering and stopping them.
    case operate = "orchestration:operate"

    static func list(_ permissions: [T3Permission]) -> String { permissions.map(\.rawValue).joined(separator: ", ") }

    static func missing(in scopes: [String]?) -> [T3Permission] {
        allCases.filter { scopes?.contains($0.rawValue) != true }
    }
}

extension T3Credentials {
    var missingPermissions: [T3Permission] { T3Permission.missing(in: scopes) }
}

struct T3Descriptor: Decodable, Sendable {
    struct Capabilities: Decodable, Sendable {
        var shellThreadFamilies: Bool?
        var shellOlderSettled: Bool?
    }

    var environmentId: String
    var label: String?
    var serverVersion: String?
    var orchestrationProtocolVersion: Int?
    var capabilities: Capabilities?
}

/// Pairing and authentication with the T3 Code server (verified on v0.1.17).
///
/// 1. The user generates a single-use code in T3.
/// 2. The code is exchanged on /oauth/token for a token bound to a P-256 key (DPoP). Unlike a Bearer
///    token, which expires after 30 days, the DPoP session renews itself as long as the bridge is
///    used at least once every 30 days.
/// 3. The token gives a ticket valid for a few minutes, which opens the WebSocket.
///
/// Sources: packages/client-runtime/src/authorization/remote.ts,
/// apps/server/src/auth/{http,EnvironmentAuth}.ts, packages/shared/src/dpop.ts.
enum T3Auth {
    /// T3's ORCHESTRATION_PROTOCOL_VERSION: the server rejects clients with a different value.
    static let protocolVersion = 2
    private static let requestTimeout = 10.0
    private static let renewalMargin = 5 * 60_000.0

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = requestTimeout
        // T3 is on this computer: the token must not go through a proxy set in the system.
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration)
    }()

    // MARK: Pairing code

    /// Accepts the code or one of the links that T3 can create: direct (`…/pair#token=CODE`), through
    /// T3's site (`…/pair?host=…#token=CODE`) or for the app (`t3code://pair?pairingUrl=…`). The
    /// address in the link counts only if it belongs to this computer, where it can indicate another
    /// port: the others are for remote devices, while the bridge runs next to T3.
    static func parsePairingInput(_ input: String) throws(ConnectionError) -> (code: String, origin: String?) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ConnectionError(.invalid, "no code entered") }
        guard text.prefixMatch(of: #/[A-Za-z][A-Za-z0-9+.\-]*:\/\//#) != nil else { return (text, nil) }
        guard let url = URLComponents(string: text), let scheme = url.scheme?.lowercased(),
            let host = url.host, !host.isEmpty
        else { throw ConnectionError(.invalid, "the link is not valid: copy it again in full") }
        let isWeb = scheme == "http" || scheme == "https"
        if !isWeb, let inner = value(of: "pairingUrl", in: url.percentEncodedQuery) {
            return try parsePairingInput(inner)
        }
        guard
            let code = value(of: "token", in: url.percentEncodedFragment)
                ?? value(of: "token", in: url.percentEncodedQuery)
        else { throw ConnectionError(.invalid, "the link does not contain a pairing code") }
        let isLocal = ["127.0.0.1", "localhost", "[::1]", "::1"].contains(host.lowercased())
        guard isWeb, isLocal else { return (code, nil) }
        var origin = URLComponents()
        origin.scheme = scheme
        origin.host = host
        origin.port = url.port
        return (code, origin.string)
    }

    /// The value of a field in `a=1&b=2`; nil if it is missing or empty.
    private static func value(of name: String, in fields: String?) -> String? {
        var components = URLComponents()
        components.percentEncodedQuery = fields?.replacing("+", with: "%20")
        let value = components.queryItems?.first { $0.name == name }?.value
        return value?.isEmpty == false ? value : nil
    }

    /// The name the bridge appears under in T3, where it can be revoked.
    private static let clientLabel = "agent-knob"

    /// Uses up the single-use code and returns credentials with all the permissions needed, and no
    /// others, even if the code would give them.
    ///
    /// T3 grants the requested ones that the code has: if one is missing, the token is valid but
    /// incomplete.
    static func pair(with baseURL: String, code: String) async throws -> T3Credentials {
        let descriptor = try await descriptor(of: baseURL)
        try assertCompatible(descriptor)
        let key = P256.Signing.PrivateKey()
        let token = try await exchangeToken(
            at: baseURL, key: key,
            fields: [
                "subject_token": code,
                "subject_token_type": "urn:t3:params:oauth:token-type:environment-bootstrap",
                "scope": T3Permission.allCases.map(\.rawValue).joined(separator: " "),
                "client_label": clientLabel,
                "client_device_type": "bot",
            ])
        let missing = T3Permission.missing(in: token.scopes)
        guard missing.isEmpty else { throw T3Error.incompletePairing(missing, leavesClient: true) }
        return T3Credentials(
            url: baseURL, environmentId: descriptor.environmentId, privateKey: .init(key),
            accessToken: token.accessToken, expiresAt: token.expiresAt, scopes: token.scopes)
    }

    // MARK: Access

    static func descriptor(of baseURL: String) async throws -> T3Descriptor {
        let data = try await request(endpoint("/.well-known/t3/environment", at: baseURL))
        guard let descriptor = try? JSONDecoder().decode(T3Descriptor.self, from: data) else {
            throw T3Error.unexpected("What responds at \(baseURL) isn't a T3 Code server")
        }
        return descriptor
    }

    static func assertCompatible(_ descriptor: T3Descriptor) throws {
        let version = descriptor.orchestrationProtocolVersion ?? 1
        guard version == protocolVersion else {
            throw T3Error.incompatible(
                "T3 Code \(descriptor.serverVersion ?? "?") uses protocol \(version), the bridge \(protocolVersion): the bridge must be updated"
            )
        }
    }

    /// Renews the token if it is about to expire. Returns nil if there is no need.
    static func renew(_ credentials: T3Credentials, force: Bool = false) async throws -> T3Credentials? {
        let remaining = credentials.expiresAt - Date().timeIntervalSince1970 * 1000
        guard force || remaining <= renewalMargin else { return nil }
        let token = try await exchangeToken(
            at: credentials.url, key: credentials.privateKey.signingKey(),
            fields: [
                "subject_token": credentials.accessToken,
                "subject_token_type": "urn:ietf:params:oauth:token-type:access_token",
            ])
        var renewed = credentials
        renewed.accessToken = token.accessToken
        renewed.expiresAt = token.expiresAt
        // T3 repeats them at every renewal.
        if !token.scopes.isEmpty { renewed.scopes = token.scopes }
        return renewed
    }

    /// The address of the WebSocket with a single-use ticket. It contains a secret: it must not go in the
    /// log.
    static func webSocketURL(for credentials: T3Credentials) async throws -> URL {
        let key = try credentials.privateKey.signingKey()
        let ticketURL = try endpoint("/api/auth/websocket-ticket/rpc", at: credentials.url)
        let proof = try dpopProof(
            key: key, method: "POST", url: ticketURL, boundTo: credentials.accessToken)
        let data = try await request(
            ticketURL, method: "POST",
            headers: ["authorization": "DPoP \(credentials.accessToken)", "dpop": proof])
        struct Reply: Decodable { var ticket: String }
        guard let ticket = (try? JSONDecoder().decode(Reply.self, from: data))?.ticket else {
            throw T3Error.unexpected("T3 didn't issue the WebSocket ticket")
        }
        let socketURL = try endpoint("/ws", at: credentials.url)
        guard var components = URLComponents(url: socketURL, resolvingAgainstBaseURL: true) else {
            throw T3Error.unexpected("invalid T3 address")
        }
        components.scheme = components.scheme == "https" ? "wss" : "ws"
        components.percentEncodedQuery = form([
            "wsTicket": ticket,
            "dpop": try dpopProof(key: key, method: "GET", url: socketURL, boundTo: ticket),
            "orchestrationProtocol": String(protocolVersion),
        ])
        guard let url = components.url else { throw T3Error.unexpected("invalid T3 address") }
        return url
    }

    /// DPoP proof (RFC 9449): an ES256 JWT that binds the request to the key.
    ///
    /// - Parameter boundTo: token or ticket to bind the proof to.
    static func dpopProof(
        key: P256.Signing.PrivateKey, method: String, url: URL, boundTo: String? = nil
    ) throws -> String {
        struct Header: Encodable {
            struct Key: Encodable { let kty, crv, x, y: String }
            let typ = "dpop+jwt"
            let alg = "ES256"
            let jwk: Key
        }
        struct Payload: Encodable {
            let htm, htu, jti: String
            let iat: Int
            let ath: String?
        }
        guard var target = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
            throw T3Error.unexpected("invalid T3 address")
        }
        target.query = nil
        target.fragment = nil
        let jwk = T3Credentials.PrivateKey(key)
        let header = Header(jwk: .init(kty: jwk.kty, crv: jwk.crv, x: jwk.x, y: jwk.y))
        let payload = Payload(
            htm: method, htu: target.string ?? "", jti: UUID().uuidString.lowercased(),
            iat: Int(Date().timeIntervalSince1970),
            ath: boundTo.map { Data(SHA256.hash(data: Data($0.utf8))).base64URL })
        let signed = "\(try JSONText.encode(header).base64URL).\(try JSONText.encode(payload).base64URL)"
        let signature = try key.signature(for: Data(signed.utf8))
        return "\(signed).\(signature.rawRepresentation.base64URL)"
    }

    // MARK: HTTP

    private static func exchangeToken(
        at baseURL: String, key: P256.Signing.PrivateKey, fields: KeyValuePairs<String, String>
    ) async throws -> (accessToken: String, expiresAt: Double, scopes: [String]) {
        struct Reply: Decodable {
            let access_token: String
            let expires_in: Double
            let scope: String?
        }
        let url = try endpoint("/oauth/token", at: baseURL)
        let grant: KeyValuePairs = [
            "grant_type": "urn:ietf:params:oauth:grant-type:token-exchange",
            "requested_token_type": "urn:ietf:params:oauth:token-type:access_token",
        ]
        let data = try await request(
            url, method: "POST",
            headers: [
                "content-type": "application/x-www-form-urlencoded",
                "dpop": try dpopProof(key: key, method: "POST", url: url),
            ],
            body: "\(form(grant))&\(form(fields))")
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else {
            throw T3Error.unexpected("Unrecognized response from T3 during the token exchange")
        }
        let scopes = (reply.scope ?? "").split(separator: " ").map(String.init)
        return (reply.access_token, Date().timeIntervalSince1970 * 1000 + reply.expires_in * 1000, scopes)
    }

    private static func endpoint(_ path: String, at baseURL: String) throws -> URL {
        guard let url = URL(string: path, relativeTo: URL(string: baseURL))?.absoluteURL else {
            throw T3Error.unexpected("invalid T3 address")
        }
        return url
    }

    /// `a=1&b=2`, with everything that isn't a letter or a digit encoded.
    private static func form(_ fields: KeyValuePairs<String, String>) -> String {
        let allowed = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._")
        return fields.map { name, value in
            "\(name)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }.joined(separator: "&")
    }

    private static func request(
        _ url: URL, method: String = "GET", headers: [String: String] = [:], body: String? = nil
    ) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = method
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = body.map { Data($0.utf8) }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (200..<300).contains(status) { return data }
        // Only the diagnostic fields: never the whole body, which could contain credentials.
        struct Problem: Decodable {
            var code, reason, credentialFailureReason, dpopFailureReason: String?
        }
        let problem = try? JSONDecoder().decode(Problem.self, from: data)
        let reason = [
            problem?.code, problem?.reason, problem?.credentialFailureReason, problem?.dpopFailureReason,
        ].compactMap(\.self).joined(separator: ", ")
        let message = "T3 responded \(status)\(reason.isEmpty ? "" : " (\(reason))")"
        if status == 401 { throw T3Error.pairingRequired(message) }
        if problem?.code == "insufficient_scope" { throw T3Error.missingPermission(message) }
        // The code had none of the requested permissions: T3 created nothing.
        throw problem?.reason == "scope_not_granted"
            ? T3Error.incompletePairing(T3Permission.allCases, leavesClient: false) : T3Error.unexpected(message)
    }
}

extension T3Credentials.PrivateKey {
    init(_ key: P256.Signing.PrivateKey) {
        let point = key.publicKey.rawRepresentation
        self.init(
            kty: "EC", crv: "P-256", x: point.prefix(32).base64URL, y: point.suffix(32).base64URL,
            d: key.rawRepresentation.base64URL)
    }

    func signingKey() throws -> P256.Signing.PrivateKey {
        guard kty == "EC", crv == "P-256", let raw = Data(base64URL: d) else {
            throw T3Error.pairingRequired("The key saved for T3 isn't valid")
        }
        return try P256.Signing.PrivateKey(rawRepresentation: raw)
    }
}
