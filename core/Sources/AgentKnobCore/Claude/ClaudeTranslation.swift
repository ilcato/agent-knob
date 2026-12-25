import Foundation

/// Translation from Claude Code's state to the knob's protocol. Pure functions only.
enum ClaudeTranslation {
    /// Claude Code's ids must not be confused with those of another program.
    private static let prefix = "claude:"

    static func threadId(of sessionId: String) -> String { prefix + sessionId }
    static func requestId(of ask: ClaudeAsk) -> String { "\(prefix)\(ask.request.sessionId):\(ask.number)" }

    /// What a session is asking now.
    enum Waiting: Sendable {
        case ask(ClaudeAsk, isAnswerable: Bool)
        /// It is waiting for the user, but the bridge does not know what for. The number changes every time it starts
        /// waiting again.
        case unknown(Int, since: Double?)
    }

    static func summary(of session: ClaudeSession, since: Double?, home: String) -> ThreadSummary {
        let status: ThreadStatus =
            switch session.status {
            case "waiting": .waiting
            case "busy": .running
            // There is no way to say that it finished: it also stops with Esc.
            default: .idle
            }
        return ThreadSummary(
            id: threadId(of: session.sessionId), project: Texts.folder(session.cwd ?? "", home: home),
            title: Texts.short(session.name ?? ""), provider: "claude", status: status, since: since.map(ISODate.text))
    }

    static func waitingItem(for waiting: Waiting, in session: String, home: String) -> WaitingItem {
        switch waiting {
        case .unknown(let number, let since):
            return .approval(
                requestId: "\(prefix)\(session):w\(number)", threadId: threadId(of: session),
                createdAt: since.map(ISODate.text), kind: "unknown", summary: "", options: [], readOnly: true)
        case .ask(let ask, let isAnswerable):
            let (shown, isComplete) = item(for: ask, home: home)
            var item = shown
            item.readOnly = true
            guard isAnswerable, isComplete else {
                // Without the ability to answer, the choices are of no use.
                if item.type == .approval { item.options = [] }
                return item
            }
            struct Source: Encodable {
                let tool: String
                let folder: String?
                let input: JSONValue
            }
            let request = ask.request
            item.revision = Fingerprint.of(
                item, from: Source(tool: request.toolName, folder: request.cwd, input: request.toolInput))
            item.readOnly = item.revision == nil ? true : nil
            return item
        }
    }

    /// The request, and whether everything being granted is visible. When in doubt, no.
    private static func item(for ask: ClaudeAsk, home: String) -> (WaitingItem, isComplete: Bool) {
        let tool = ask.request.toolName
        let input = ask.request.toolInput
        // An option that is off is the same as none.
        let fields = (input.fields ?? [:]).filter { ![.null, .bool(false)].contains($0.value) }
        func text(_ name: String) -> String { fields[name]?.text ?? "" }
        func path(_ name: String) -> String { Texts.oneLine(Texts.withTilde(text(name), home: home)) }

        switch tool {
        case "AskUserQuestion":
            return question(ask)
        case "Bash":
            let command = Texts.trim(text("command"))
            return approval(
                ask, kind: "command", summary: firstLine(command),
                detail: Texts.command(command, in: ask.otherFolder, home: home), reason: text("description"),
                isComplete: !command.isEmpty && ask.request.cwd != nil
                    // For example outside the sandbox: the text of the command does not say so.
                    && Set(fields.keys).isSubset(of: ["command", "description", "timeout", "run_in_background"]))
        case "Write":
            // Writing over a file removes what was there: here it would not be visible.
            return approval(
                ask, kind: "file-change", summary: path("file_path"),
                detail: "+ \(path("file_path"))\n\(marked("+", text("content")))",
                isComplete: Set(fields.keys) == ["file_path", "content"] && !ask.isOverwriting
                    // For any other path there is no knowing whether the file already exists.
                    && text("file_path").hasPrefix("/"))
        case "Edit":
            let everywhere = fields["replace_all"] == .bool(true) ? " (replace_all)" : ""
            return approval(
                ask, kind: "file-change", summary: path("file_path"),
                detail: "\(path("file_path"))\(everywhere)\n\(marked("-", text("old_string")))\n\(marked("+", text("new_string")))",
                isComplete: Set(fields.keys).subtracting(["replace_all"]) == ["file_path", "old_string", "new_string"]
                    && isShown(from: text("old_string"), to: text("new_string")))
        case "ExitPlanMode":
            // In the terminal the user also chooses how to continue.
            return approval(ask, kind: "permission", detail: Texts.trim(text("plan")), isComplete: false)
        default:
            let kind =
                tool.hasPrefix("mcp__") ? "mcp-elicitation"
                : ["Read", "Glob", "Grep"].contains(tool) ? "file-read"
                : ["MultiEdit", "NotebookEdit"].contains(tool) ? "file-change" : "permission"
            let lines = (input.fields ?? [:]).sorted { $0.key < $1.key }
                .map { "\(Texts.oneLine($0.key)): \(written($0.value))" }
            let main = ["url", "file_path", "path", "query", "pattern"].lazy.map(text).first { !$0.isEmpty }
            return approval(
                ask, kind: kind, summary: ([tool] + [main].compactMap(\.self)).joined(separator: " "),
                detail: ([Texts.oneLine(tool)] + lines).joined(separator: "\n"),
                // For a notebook, what gets removed is not visible.
                isComplete: input.fields != nil && tool != "NotebookEdit")
        }
    }

    /// A text on one line is read as it is. One on several lines could look like another field.
    private static func written(_ value: JSONValue) -> String {
        if let text = value.text, Texts.oneLine(text) == text { return text }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "?"
    }

    private static func firstLine(_ text: String) -> String { String(text.unicodeScalars.prefix { $0 != "\n" }) }

    /// What is read makes clear everything that changes. The final line break is not visible: if it is on one side
    /// only, the next line in the file would join this one. The Windows one looks the same as the other.
    private static func isShown(from old: String, to new: String) -> Bool {
        let (old, new) = (old.unicodeScalars, new.unicodeScalars)
        return !old.contains("\r") && !new.contains("\r")
            && (old.isEmpty || new.isEmpty || (old.last == "\n") == (new.last == "\n"))
    }

    private static func marked(_ sign: String, _ text: String) -> String {
        var lines = text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }
        return lines.map { sign + String($0) }.joined(separator: "\n")
    }

    private static func approval(
        _ ask: ClaudeAsk, kind: String, summary: String? = nil, detail: String, reason: String = "", isComplete: Bool
    ) -> (WaitingItem, Bool) {
        let shown = Texts.clip(detail, to: KnobProtocol.Limits.longText)
        let reason = Texts.clip(Texts.trim(reason), to: KnobProtocol.Limits.longText)
        let item = WaitingItem.approval(
            requestId: requestId(of: ask), threadId: threadId(of: ask.request.sessionId), createdAt: ISODate.text(ask.askedAt),
            kind: kind, summary: Texts.short(summary ?? firstLine(detail)),
            detail: shown.text.isEmpty ? nil : shown.text, reason: reason.text.isEmpty ? nil : reason.text,
            // Claude Code does not tell the hook how the terminal's other entries ("don't ask again…") are worded.
            options: ["accept", "decline", "cancel"].map { ApprovalOption(decision: $0) },
            truncated: shown.isCut || reason.isCut ? true : nil)
        return (item, isComplete)
    }

    // MARK: Questions

    private static func questions(of ask: ClaudeAsk) -> [[String: JSONValue]] {
        (ask.request.toolInput.fields?["questions"]?.items ?? []).compactMap(\.fields)
    }

    private static func options(of question: [String: JSONValue]) -> [[String: JSONValue]] {
        (question["options"]?.items ?? []).compactMap(\.fields)
    }

    private static func shortId(ofQuestionAt index: Int) -> String { "q\(index + 1)" }

    private static func question(_ ask: ClaudeAsk) -> (WaitingItem, Bool) {
        let source = questions(of: ask)
        let limits = KnobProtocol.Limits.self
        var isCut = source.count > limits.questions
        func short(_ value: JSONValue?) -> String {
            let text = value?.text ?? ""
            isCut = isCut || Texts.isShortCut(text)
            return Texts.short(text)
        }
        let shown = source.prefix(limits.questions).enumerated().map { index, question in
            let text = Texts.clip(question["question"]?.text ?? "", to: limits.longText)
            let options = options(of: question)
            isCut = isCut || text.isCut || options.count > limits.options
            return Question(
                id: shortId(ofQuestionAt: index), header: short(question["header"]), question: text.text,
                options: options.prefix(limits.options).map { option in
                    let description = short(option["description"])
                    return QuestionOption(label: short(option["label"]), description: description.isEmpty ? nil : description)
                },
                multiSelect: question["multiSelect"] == .bool(true) ? true : nil,
                // In the terminal there is always an entry for typing something else.
                allowCustomAnswer: true)
        }
        let texts = source.map { $0["question"]?.text ?? "" }
        // For example a preview of what is being chosen: on the knob it would not be visible.
        let isAllShown = source.allSatisfy { question in
            Set(question.keys).isSubset(of: ["question", "header", "multiSelect", "options"])
                && options(of: question).allSatisfy { option in
                    Set(option.filter { $0.value != .null }.keys).isSubset(of: ["label", "description"])
                }
        }
        let isComplete =
            isAllShown && (1...limits.questions).contains(source.count) && Set(texts).count == texts.count
            && source.count == ask.request.toolInput.fields?["questions"]?.items?.count
            && !texts.contains { $0.isEmpty || $0.contains("\u{FFFD}") }
            && zip(shown, source).allSatisfy { question, source in
                let labels = question.options.map(\.label)
                return !labels.isEmpty && Set(labels).count == labels.count && !labels.contains("")
                    && !options(of: source).contains { $0["label"]?.text?.contains("\u{FFFD}") != false }
                    // Multiple answers go back in a single text, separated by commas.
                    && (question.multiSelect != true || !options(of: source).contains { $0["label"]?.text?.contains(",") == true })
            }
        let item = WaitingItem.question(
            requestId: requestId(of: ask), threadId: threadId(of: ask.request.sessionId), createdAt: ISODate.text(ask.askedAt),
            questions: shown, truncated: isCut ? true : nil)
        return (item, isComplete)
    }

    /// The knob's answers as Claude Code wants them: for each question, its text and the chosen labels. nil if one
    /// does not match.
    static func values(of answers: [String: KnobAnswer.Selection], for ask: ClaudeAsk) -> [String: String]? {
        var values: [String: String] = [:]
        for (index, question) in questions(of: ask).enumerated() {
            guard let text = question["question"]?.text else { return nil }
            let labels = options(of: question).prefix(KnobProtocol.Limits.options).compactMap { $0["label"]?.text }
            let chosen: [String]
            switch answers[shortId(ofQuestionAt: index)] {
            case .one(let label): chosen = [label]
            case .many(let many): chosen = many
            case nil: return nil
            }
            // In the question's order, as the terminal would do.
            let originals = labels.filter { chosen.contains(Texts.short($0)) }
            guard originals.count == chosen.count, !originals.isEmpty else { return nil }
            values[text] = originals.joined(separator: ", ")
        }
        return values.isEmpty ? nil : values
    }
}
