import Foundation
import Testing

@testable import AgentKnobCore

/// The Claude Code settings belong to the user: only the hook is added and removed.
final class ClaudeSettingsTests {
    private let folder = URL.temporaryDirectory.appending(path: "ak-\(UUID().uuidString)")

    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: folder) }

    private func settings(_ text: String?, program: String = "/App with spaces/user's/agent-knob-claude-hook") throws -> ClaudeSettings {
        let file = folder.appending(path: "settings.json")
        if let text { try Data(text.utf8).write(to: file) }
        return ClaudeSettings(file: file, program: program, socket: "/s/hook.sock")
    }

    private func read(_ settings: ClaudeSettings) throws -> String {
        String(decoding: try Data(contentsOf: settings.file), as: UTF8.self)
    }

    static let files = [
        "{}", "{}\n", "{\n}\n", "{ }",
        "{\n  \"model\": \"opus\",\n  \"permissions\": {\"allow\": [\"Bash(ls:*)\"]}\n}\n",
        "{\"model\":\"opus\",\"n\":1.50,\"u\":\"caf\\u00e9 \\/ {[\"}",
        "{\n\t\"b\": 1,\n\t\"a\": [ 1,2 ]\n}",
        "{\n    \"hooks\": {\n        \"Stop\": [{\"hooks\": [{\"type\": \"command\", \"command\": \"say done\"}]}]\n    },\n    \"z\": null\n}\n",
        "{\n  \"hooks\": {\n    \"PermissionRequest\": [\n      {\n        \"matcher\": \"Bash\",\n        \"hooks\": [{\"type\": \"command\", \"command\": \"mine\"}]\n      }\n    ]\n  }\n}\n",
    ]

    @Test(arguments: files)
    func `connecting adds only the hook, and disconnecting puts the file back as it was`(text: String) throws {
        let settings = try settings(text)
        #expect(settings.isInstalled == false)
        try settings.install()
        #expect(settings.isInstalled == true)
        let installed = try read(settings)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(installed.utf8)) as? [String: Any])
        let entries = try #require((object["hooks"] as? [String: Any])?["PermissionRequest"] as? [[String: Any]])
        let hook = try #require((entries.last?["hooks"] as? [[String: Any]])?.first)
        #expect(hook["type"] as? String == "command" && hook["timeout"] as? Int == 86_400)
        #expect(hook["command"] as? String == #"[ ! -x '/App with spaces/user'\''s/agent-knob-claude-hook' ] || '/App with spaces/user'\''s/agent-knob-claude-hook' '/s/hook.sock'"#)
        // Doing it again does not add another one.
        try settings.install()
        #expect(try read(settings) == installed)
        try settings.uninstall()
        // Everything else stayed as it was, spaces included.
        let isBlank = text.allSatisfy { "{} \n".contains($0) }
        let after = try read(settings)
        #expect(isBlank ? after.filter { !$0.isWhitespace } == "{}" : after == text)
        #expect(settings.isInstalled == false)
        try settings.uninstall()
    }

    @Test func `the hook is written in the style of the file`() throws {
        let settings = try settings("{\n    \"model\": \"opus\"\n}\n", program: "/a/agent-knob-claude-hook")
        try settings.install()
        #expect(try read(settings) == """
            {
                "model": "opus",
                "hooks": {
                    "PermissionRequest": [
                        {
                            "hooks": [
                                {
                                    "type": "command",
                                    "command": "[ ! -x '/a/agent-knob-claude-hook' ] || '/a/agent-knob-claude-hook' '/s/hook.sock'",
                                    "timeout": 86400
                                }
                            ]
                        }
                    ]
                }
            }

            """)
        // What is shown to the user beforehand is what gets written.
        let shown = settings.change
        #expect(shown.path == settings.file.path)
        let written = try JSONSerialization.jsonObject(with: Data(read(settings).utf8)) as? NSDictionary
        let promised = try JSONSerialization.jsonObject(with: Data("{\(shown.text)}".utf8)) as? NSDictionary
        #expect(written?["hooks"] as? NSDictionary == promised?["hooks"] as? NSDictionary)
    }

    @Test func `without settings it creates new ones, readable only by the user`() throws {
        let settings = try settings(nil)
        try settings.install()
        #expect(settings.isInstalled == true)
        #expect(try FileManager.default.attributesOfItem(atPath: settings.file.path)[.posixPermissions] as? Int == 0o600)
    }

    @Test func `a link stays a link, and the permissions stay the same`() throws {
        let real = folder.appending(path: "dotfiles.json")
        try Data("{\"a\": 1}".utf8).write(to: real)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: real.path)
        let settings = try settings(nil)
        try FileManager.default.createSymbolicLink(at: settings.file, withDestinationURL: real)
        try settings.install()
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: settings.file.path) == real.path)
        #expect(String(decoding: try Data(contentsOf: real), as: UTF8.self).contains("agent-knob"))
        #expect(try FileManager.default.attributesOfItem(atPath: real.path)[.posixPermissions] as? Int == 0o640)
    }

    /// For example because it is on a disconnected disk: a new file would take the place of the link.
    @Test func `a link to a file that is not there is not replaced`() throws {
        let settings = try settings(nil)
        let missing = folder.appending(path: "disk/settings.json").path
        try FileManager.default.createSymbolicLink(atPath: settings.file.path, withDestinationPath: missing)
        #expect(throws: ClaudeSettings.Failure.self) { try settings.install() }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: settings.file.path) == missing)
        #expect(!FileManager.default.fileExists(atPath: missing))
    }

    @Test(arguments: [
        "not json", "{\"a\": 1,}", "// comment\n{}", "[]", "{\"hooks\": []}", "{\"hooks\": {\"PermissionRequest\": {}}}",
        "{\"hooks\": {}, \"hooks\": {}}", "{\"a\": 1} {}",
    ])
    func `it does not touch a file it does not understand`(text: String) throws {
        let settings = try settings(text)
        #expect(throws: ClaudeSettings.Failure.self) { try settings.install() }
        #expect(try read(settings) == text)
    }

    @Test func `if hooks are turned off it says so, and does not write`() throws {
        let settings = try settings("{\"disableAllHooks\": true}")
        #expect(throws: ClaudeSettings.Failure.hooksDisabled) { try settings.install() }
        #expect(settings.isInstalled == false)
        #expect(try read(settings) == "{\"disableAllHooks\": true}")
    }

    @Test func `another copy of the app is replaced, the user's one stays`() throws {
        let old = try settings(Self.files.last, program: "/old-copy/agent-knob-claude-hook")
        try old.install()
        let new = try settings(nil, program: "/new-copy/agent-knob-claude-hook")
        #expect(new.isInstalled == false)
        try new.install()
        let text = try read(new)
        #expect(!text.contains("old-copy") && text.contains("new-copy") && text.contains("\"mine\""))
        try new.uninstall()
        #expect(try read(new) == Self.files.last)
    }

    @Test func `if the user put it together with a hook of their own, it does not remove it silently`() throws {
        let text = #"{"hooks":{"PermissionRequest":[{"hooks":[{"type":"command","command":"mine"},{"type":"command","command":"/x/agent-knob-claude-hook s"}]}]}}"#
        let settings = try settings(text)
        #expect(throws: ClaudeSettings.Failure.self) { try settings.uninstall() }
        #expect(try read(settings) == text)
    }
}
