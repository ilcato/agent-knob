import Crypto
import Foundation
import Testing

@testable import AgentKnobCore

struct T3AuthTests {
    @Test func `the DPoP proof is signed and bound to method, address and token`() throws {
        let key = P256.Signing.PrivateKey()
        let proof = try T3Auth.dpopProof(
            key: key, method: "POST", url: URL(string: "http://127.0.0.1:3773/oauth/token?x=1#y")!,
            boundTo: "token")
        let parts = proof.split(separator: ".").map(String.init)
        try #require(parts.count == 3)
        let header = try JSONDecoder().decode(JSONValue.self, from: #require(Data(base64URL: parts[0])))
        guard case .object(let fields) = header, case .object(let jwk) = fields["jwk"],
            case .string(let x) = jwk["x"], case .string(let y) = jwk["y"]
        else { throw CocoaError(.coderInvalidValue) }
        #expect(jwk["d"] == nil)
        #expect(try #require(Data(base64URL: x)) + #require(Data(base64URL: y)) == key.publicKey.rawRepresentation)
        let payload = object(String(decoding: try #require(Data(base64URL: parts[1])), as: UTF8.self))
        #expect(payload["htm"] as? String == "POST")
        #expect(payload["htu"] as? String == "http://127.0.0.1:3773/oauth/token")
        #expect(payload["ath"] as? String == Data(SHA256.hash(data: Data("token".utf8))).base64URL)
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: #require(Data(base64URL: parts[2])))
        #expect(key.publicKey.isValidSignature(signature, for: Data("\(parts[0]).\(parts[1])".utf8)))
    }

    @Test(arguments: [
        (" ABCD2345EFGH\n", "ABCD2345EFGH", nil),
        ("http://127.0.0.1:3773/pair#token=ABCD", "ABCD", "http://127.0.0.1:3773"),
        ("https://t3.example/pair?host=https%3A%2F%2Fmac.example&label=Mac#token=ABCD", "ABCD", nil),
        (
            "t3code://pair?pairingUrl=http%3A%2F%2Flocalhost%3A3773%2Fpair%23token%3DABCD", "ABCD",
            "http://localhost:3773"
        ),
        ("http://[::1]:3773/pair?token=A%2BB", "A+B", "http://[::1]:3773"),
    ] as [(String, String, String?)])
    func `it recognizes the code and the three kinds of pairing link`(
        input: String, code: String, origin: String?
    ) throws {
        let parsed = try T3Auth.parsePairingInput(input)
        #expect(parsed.code == code && parsed.origin == origin)
    }

    @Test(arguments: [
        ("http://127.0.0.1:3773/pair", "does not contain"), ("http://", "is not valid"), (" ", "no code"),
    ])
    func `it explains what is wrong with the pasted text`(input: String, reason: String) {
        let error = #expect(throws: ConnectionError.self) { try T3Auth.parsePairingInput(input) }
        #expect(error?.message.contains(reason) == true)
    }
}
