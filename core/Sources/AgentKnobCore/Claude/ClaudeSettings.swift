import ClaudeHook
import Foundation

/// The hook in Claude Code's user settings. It adds it and removes it, without touching anything else.
struct ClaudeSettings: Sendable {
    enum Failure: Error, CustomStringConvertible {
        case unreadable
        /// The user has turned off all hooks: ours would not start.
        case hooksDisabled
        case notWritten

        var description: String {
            switch self {
            case .unreadable: "the Claude Code settings can't be read, so they were not changed"
            case .hooksDisabled: "hooks are turned off in the Claude Code settings (disableAllHooks)"
            case .notWritten: "the Claude Code settings can't be written"
            }
        }
    }

    private static let path = ["hooks", "PermissionRequest"]
    /// Seconds. As long as the dialog is open the hook must be able to answer; when it times out the dialog stays.
    private static let timeout = 86_400

    let file: URL
    /// The hook's program, inside the app.
    let program: String
    /// Where the bridge listens.
    let socket: String

    /// If the app is no longer there, the command does nothing and gives no error.
    private var command: String {
        let words = [program, socket].map { "'\($0.replacing("'", with: "'\\''"))'" }
        return "[ ! -x \(words[0]) ] || \(words[0]) \(words[1])"
    }

    private struct Entry: Codable, Equatable {
        struct Hook: Codable, Equatable {
            var type: String?
            var command: String?
            var timeout: Double?
        }
        var hooks: [Hook]?
    }

    private var entry: Data {
        Data(#"{"hooks":[{"type":"command","command":\#(JSONEditor.quoted(command)),"timeout":\#(Self.timeout)}]}"#.utf8)
    }

    /// What gets added, as it must be shown to the user before doing it.
    var change: SettingsChange {
        let entry = JSONEditor.format(entry, indent: "  ", level: 2)
        return SettingsChange(
            path: file.path,
            text: "\"hooks\": {\n  \"PermissionRequest\": [\n    \(entry)\n  ]\n}")
    }

    /// An entry that contains only our hook, from this version or another one.
    private static func isOurs(_ element: Data) -> Bool {
        guard let hooks = (try? JSONDecoder().decode(Entry.self, from: element))?.hooks, !hooks.isEmpty else { return false }
        return hooks.allSatisfy { $0.command?.contains(ClaudeHook.programName) == true }
    }

    /// Our hook is there, and it calls this program on this socket. If the file can't be read there is no way to say
    /// that it is missing.
    var isInstalled: Bool? {
        guard let editor = try? JSONEditor(read()), let elements = try? editor.elements(at: Self.path) else { return nil }
        let wanted = try? JSONDecoder().decode(Entry.self, from: entry)
        return !areHooksDisabled(editor) && elements.contains { (try? JSONDecoder().decode(Entry.self, from: $0)) == wanted }
    }

    private func areHooksDisabled(_ editor: JSONEditor) -> Bool {
        struct Switches: Decodable { var disableAllHooks: Bool? }
        return (try? JSONDecoder().decode(Switches.self, from: editor.data))?.disableAllHooks == true
    }

    func install() throws(Failure) {
        try change { editor throws(JSONEditor.Failure) in
            // The one from another version, or from another copy of the app, must be replaced.
            try editor.remove(at: Self.path, where: Self.isOurs)
            try editor.append(entry, at: Self.path)
        }
    }

    func uninstall() throws(Failure) {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        try change(evenIfDisabled: true) { editor throws(JSONEditor.Failure) in
            try editor.remove(at: Self.path, where: Self.isOurs)
            // If the user put it together with a hook of their own, removing it is up to them.
            let rest = try editor.elements(at: Self.path)
            guard !rest.contains(where: { String(decoding: $0, as: UTF8.self).contains(ClaudeHook.programName) }) else {
                throw .unexpected
            }
        }
    }

    private func read() throws -> Data {
        let files = FileManager.default
        if files.fileExists(atPath: target.path) { return try Data(contentsOf: target) }
        // The link is there and the file is not, for example because it is on a disconnected disk: don't replace it.
        if (try? files.destinationOfSymbolicLink(atPath: file.path)) != nil { throw Failure.unreadable }
        // A file that is not there yet counts as an empty one.
        return Data()
    }

    /// The real file: whoever keeps their settings in another folder has only a link here.
    private var target: URL { file.resolvingSymlinksInPath() }

    private func change(
        evenIfDisabled: Bool = false, _ body: (inout JSONEditor) throws(JSONEditor.Failure) -> Void
    ) throws(Failure) {
        let original: Data
        var editor: JSONEditor
        do {
            original = try read()
            editor = try JSONEditor(original)
            if !evenIfDisabled, areHooksDisabled(editor) { throw Failure.hooksDisabled }
            let others = try Self.others(in: editor)
            try body(&editor)
            // Before writing: everything else must have stayed as it was.
            guard try Self.others(in: editor) == others else { throw Failure.unreadable }
        } catch let failure as Failure {
            throw failure
        } catch {
            throw .unreadable
        }
        guard editor.data != original else { return }
        do {
            // Claude Code may have changed it an instant ago.
            guard try read() == original else { throw Failure.notWritten }
            let files = FileManager.default
            let permissions = try? files.attributesOfItem(atPath: target.path)[.posixPermissions]
            try editor.data.write(to: target, options: .atomic)
            try files.setAttributes([.posixPermissions: permissions ?? 0o600], ofItemAtPath: target.path)
        } catch {
            throw .notWritten
        }
    }

    /// The contents of the file without our entries, to compare them.
    private static func others(in editor: JSONEditor) throws -> NSDictionary {
        var editor = editor
        try editor.remove(at: path, where: isOurs)
        let settings = try JSONSerialization.jsonObject(with: editor.data) as? NSDictionary
        guard let settings = settings?.mutableCopy() as? NSMutableDictionary else { throw Failure.unreadable }
        // An empty object is the same as none.
        if let hooks = (settings["hooks"] as? NSDictionary)?.mutableCopy() as? NSMutableDictionary {
            if (hooks["PermissionRequest"] as? NSArray)?.count == 0 { hooks.removeObject(forKey: "PermissionRequest") }
            settings["hooks"] = hooks.count == 0 ? nil : hooks
        }
        return settings
    }
}
