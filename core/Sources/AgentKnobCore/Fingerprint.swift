import Crypto
import Foundation

enum Fingerprint {
    /// 32 hexadecimal digits.
    static func of(_ data: Data) -> String {
        SHA256.hash(data: data).prefix(16).map { byte in
            let digits = String(byte, radix: 16)
            return digits.count == 1 ? "0\(digits)" : digits
        }.joined()
    }

    static func of(_ text: String) -> String { of(Data(text.utf8)) }

    /// Of what a request shows and of what is behind it, including the parts that were cut; nil if it can't
    /// be computed, and then the request can't be answered either.
    static func of(_ item: WaitingItem, from source: some Encodable) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(Contents(shown: item, source: source))).map(of)
    }

    private struct Contents<Source: Encodable>: Encodable {
        let shown: WaitingItem
        let source: Source
    }
}
