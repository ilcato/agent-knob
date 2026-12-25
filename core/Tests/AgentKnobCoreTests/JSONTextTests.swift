import Foundation
import Testing

@testable import AgentKnobCore

struct JSONTextTests {
    @Test(arguments: [
        (#""x\ud83d""#, #""x\ufffd""#),
        (#""\ud83d\ude00""#, #""\ud83d\ude00""#),
        (#""\udc00a\uD83Dy""#, #""\ufffda\ufffdy""#),
        // Here the backslash is a character of the text, not the start of a sequence.
        (#""\\ud83d""#, #""\\ud83d""#),
        (#""\\\ud83d""#, #""\\\ufffd""#),
        (#""\ud83d\ud83d\ude00""#, #""\ufffd\ud83d\ude00""#),
    ])
    func `it repairs only emoji cut in half`(json: String, expected: String) {
        #expect(String(decoding: JSONText.repairingSurrogates(Data(json.utf8)), as: UTF8.self) == expected)
    }
}
