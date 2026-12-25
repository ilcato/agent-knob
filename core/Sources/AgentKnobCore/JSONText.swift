import Foundation

enum JSONText {
    static func encode(_ message: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return try encoder.encode(message)
    }

    /// JavaScript can cut an emoji in half and write only one of its two parts, for example
    /// `\ud83d`. JSONDecoder would reject the whole message: the part left alone becomes U+FFFD.
    static func repairingSurrogates(_ json: Data) -> Data {
        guard json.range(of: Data(#"\ud"#.utf8)) != nil || json.range(of: Data(#"\uD"#.utf8)) != nil else {
            return json
        }
        var bytes = [UInt8](json)
        var index = 0
        while index < bytes.count {
            guard bytes[index] == UInt8(ascii: "\\") else {
                index += 1
                continue
            }
            guard let unit = escapedUnit(bytes, at: index) else {
                // Another sequence, such as `\n` or `\\`: two bytes.
                index += 2
                continue
            }
            if (0xD800..<0xDC00).contains(unit), let next = escapedUnit(bytes, at: index + 6),
                (0xDC00..<0xE000).contains(next)
            {
                index += 12
                continue
            }
            if (0xD800..<0xE000).contains(unit) {
                bytes.replaceSubrange(index..<index + 6, with: Array(#"\ufffd"#.utf8))
            }
            index += 6
        }
        return Data(bytes)
    }

    /// The value of `\uXXXX` at that position, if there is one.
    private static func escapedUnit(_ bytes: [UInt8], at index: Int) -> UInt16? {
        guard index + 6 <= bytes.count, bytes[index] == UInt8(ascii: "\\"),
            bytes[index + 1] == UInt8(ascii: "u")
        else { return nil }
        return UInt16(String(decoding: bytes[index + 2..<index + 6], as: UTF8.self), radix: 16)
    }
}
