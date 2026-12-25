/// Cleaning of the agents' texts before sending them to the knob. The limits are counted in single
/// Unicode characters (scalars), not in the groups that Swift calls `Character`.
enum Texts {
    /// The spaces of JavaScript (`\s`), which these texts are written with.
    private static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: true
        default: false
        }
    }

    /// A character that a screen doesn't draw, or that reorders the text nearby. Newline and tab
    /// stay.
    private static func isUndrawn(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09, 0x0A: return false
        case 0x00..<0x20, 0x7F...0x9F: return true
        case 0x20..<0x7F: return false
        default:
            let properties = scalar.properties
            switch properties.generalCategory {
            case .lineSeparator, .paragraphSeparator, .format: return true
            default: return properties.isDefaultIgnorableCodePoint
            }
        }
    }

    static func trim(_ text: String) -> String {
        let scalars = text.unicodeScalars
        guard let first = scalars.firstIndex(where: { !isSpace($0) }),
            let last = scalars.lastIndex(where: { !isSpace($0) })
        else { return "" }
        return String(scalars[first...last])
    }

    /// In a command to approve, invisible characters become readable: `<U+202E>`.
    static func visible(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        var previous: Unicode.Scalar?
        for scalar in text.unicodeScalars {
            // A Windows newline counts as a single one.
            if previous == "\r", scalar != "\n" { result.append(contentsOf: escaped("\r").unicodeScalars) }
            previous = scalar
            if scalar == "\r" { continue }
            if isUndrawn(scalar) {
                result.append(contentsOf: escaped(scalar).unicodeScalars)
            } else {
                result.append(scalar)
            }
        }
        if previous == "\r" { result.append(contentsOf: escaped("\r").unicodeScalars) }
        return String(result)
    }

    private static func escaped(_ scalar: Unicode.Scalar) -> String {
        let code = String(scalar.value, radix: 16, uppercase: true)
        return "<U+\(String(repeating: "0", count: max(0, 4 - code.count)))\(code)>"
    }

    static func clip(_ text: String, to limit: Int) -> (text: String, isCut: Bool) {
        let visible = visible(text)
        let scalars = visible.unicodeScalars
        guard scalars.count > limit else { return (visible, false) }
        return (String(scalars.prefix(limit - 1)) + "…", true)
    }

    /// A single line, within the limit of the short texts.
    static func short(_ text: String) -> String { shortened(text).text }

    /// true if the knob sees only the beginning of that text.
    static func isShortCut(_ text: String) -> Bool { shortened(text).isCut }

    private static func shortened(_ text: String) -> (text: String, isCut: Bool) {
        var line = String.UnicodeScalarView()
        for scalar in trim(text).unicodeScalars {
            if !isSpace(scalar) {
                line.append(scalar)
            } else if line.last != " " {
                line.append(" ")
            }
        }
        return clip(String(line), to: KnobProtocol.Limits.shortText)
    }

    /// In paths the home folder becomes `~`: it shortens what has to be read.
    static func withTilde(_ path: String, home: String) -> String {
        guard !home.isEmpty, let rest = dropping(home, from: path), rest.isEmpty || rest.unicodeScalars.first == "/" else {
            return path
        }
        return "~\(rest)"
    }

    /// The text without that prefix; nil if it doesn't begin like that. Unlike `hasPrefix`, it isn't
    /// fooled by an invisible character that follows the prefix and joins its last letter.
    static func dropping(_ prefix: String, from text: String) -> String? {
        let scalars = text.unicodeScalars
        guard scalars.starts(with: prefix.unicodeScalars) else { return nil }
        return String(scalars.dropFirst(prefix.unicodeScalars.count))
    }

    /// Without newlines, which would make a name look like a line of its own. The scalars are what is checked:
    /// for Swift the Windows newline is a single `Character`, different from `\n`.
    static func oneLine(_ text: String) -> String {
        var line = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if scalar == "\n" || scalar == "\r" {
                line.append(contentsOf: escaped(scalar).unicodeScalars)
            } else {
                line.append(scalar)
            }
        }
        return String(line)
    }

    /// A command, with the folder it starts in if it isn't the one that can be read next to it: the same command
    /// elsewhere does something else.
    static func command(_ command: String, in folder: String?, home: String) -> String {
        guard let folder else { return command }
        return "cwd: \(oneLine(withTilde(folder, home: home)))\n\(command)"
    }

    /// The name of a folder, to say which project it is.
    static func folder(_ path: String, home: String) -> String {
        guard path != home else { return "~" }
        let name = path.split(separator: "/").last.map(String.init)
        return short(name ?? path)
    }

    // MARK: Commands

    /// The command that a shell must run, without the shell that runs it: `/bin/zsh -lc 'ls -l'` becomes `ls
    /// -l`, as in Codex's terminal. If it isn't exactly like that it stays whole: nothing is hidden.
    static func script(of command: String) -> String {
        guard let words = shellWords(command), words.count == 3, shells.contains(words[0]),
            ["-lc", "-c"].contains(words[1]), !trim(words[2]).isEmpty
        else { return command }
        return trim(words[2])
    }

    /// Only the system ones: another program with the same name must be shown.
    private static let shells: Set = [
        "/bin/zsh", "/bin/bash", "/bin/sh", "/usr/bin/zsh", "/usr/bin/bash", "/usr/bin/sh",
    ]

    /// The words of a command, with the quoting rules of a POSIX shell. nil if there is something that only a
    /// shell could read.
    static func shellWords(_ command: String) -> [String]? {
        var words: [String] = []
        var word: String.UnicodeScalarView?
        var quote: Unicode.Scalar?
        var isEscaped = false
        for scalar in command.unicodeScalars {
            if isEscaped {
                // Between double quotes the backslash counts only before these.
                if quote == "\"", !"$`\"\\\n".unicodeScalars.contains(scalar) { word?.append("\\") }
                if scalar != "\n" { word?.append(scalar) }
                isEscaped = false
            } else if scalar == "\\", quote != "'" {
                word = word ?? .init()
                isEscaped = true
            } else if let open = quote {
                if scalar == open { quote = nil } else { word?.append(scalar) }
            } else if scalar == "'" || scalar == "\"" {
                word = word ?? .init()
                quote = scalar
            } else if [" ", "\t", "\n"].contains(scalar) {
                if let done = word { words.append(String(done)) }
                word = nil
            } else {
                word = word ?? .init()
                word?.append(scalar)
            }
        }
        guard quote == nil, !isEscaped else { return nil }
        if let done = word { words.append(String(done)) }
        return words
    }

    /// The words as they would be written in a terminal.
    static func shellCommand(_ words: [String]) -> String {
        words.map { word in
            let isPlain = !word.isEmpty && word.unicodeScalars.allSatisfy(plain.contains)
            return isPlain ? word : "'\(word.replacing("'", with: "'\\''"))'"
        }.joined(separator: " ")
    }

    private static let plain = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789@%_+=:,./-".unicodeScalars)
}
