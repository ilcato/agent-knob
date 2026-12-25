import Foundation

/// The `claude` command, used for one thing only: knowing which sessions there are and what they are doing.
struct ClaudeProgram: Sendable {
    enum Failure: Error, CustomStringConvertible {
        case missing
        case failed(Int32)
        case timedOut

        var description: String {
            switch self {
            case .missing: "the claude command can't be found"
            case .failed(let code): "claude agents ended with an error (\(code))"
            case .timedOut: "claude agents is not responding"
            }
        }
    }

    /// The only arguments the bridge runs it with.
    static let arguments = ["agents", "--json", "--all"]
    private static let limit = 10.0

    let path: String
    let environment: [String: String]

    /// Where Anthropic's installer, Homebrew and npm put it. An app does not inherit the terminal's PATH.
    static func find(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> ClaudeProgram? {
        let files = FileManager.default
        let nodes = (try? files.contentsOfDirectory(atPath: "\(home)/.nvm/versions/node")) ?? []
        let folders =
            (environment["PATH"] ?? "").split(separator: ":").map(String.init) + [
                "\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.claude/local", "\(home)/.bun/bin",
                "\(home)/.npm-global/bin", "\(home)/.volta/bin",
            ] + nodes.sorted().reversed().map { "\(home)/.nvm/versions/node/\($0)/bin" }
        return folders.map { "\($0)/claude" }.first(where: files.isExecutableFile)
            .map { ClaudeProgram(path: $0, environment: environment) }
    }

    func sessions() async throws -> [ClaudeSession] {
        let output = try await Self.run(path, Self.arguments, environment)
        return try JSONDecoder().decode([ClaudeSession].self, from: output)
    }

    /// true if that session is driven by another program, like T3, and not by whoever is at the terminal or in the
    /// Claude app: Claude Code does not say so, but it shows from how it was started. nil if there is no way to know.
    static func isDriven(_ pid: Int) async -> Bool? {
        #if os(Linux)
            guard let line = FileManager.default.contents(atPath: "/proc/\(pid)/cmdline"), !line.isEmpty else { return nil }
            let arguments = String(decoding: line, as: UTF8.self).replacing("\0", with: " ")
        #else
            guard let line = try? await run("/bin/ps", ["-o", "args=", "-p", String(pid)], [:]), !line.isEmpty
            else { return nil }
            let arguments = String(decoding: line, as: UTF8.self)
        #endif
        // The Claude desktop app uses its own copies, which it keeps in several folders of this one, and can hide the options
        // with `--args-from-env`.
        if arguments.contains("/Library/Application Support/Claude/") { return false }
        return arguments.contains(#/--(input|output)-format[ =]stream-json|--args-from-env/#)
    }

    private static func run(_ path: String, _ arguments: [String], _ environment: [String: String]) async throws -> Data {
        guard FileManager.default.isExecutableFile(atPath: path) else { throw Failure.missing }
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        // The variables of a session the bridge may have been started from have nothing to do with it.
        process.environment = environment.filter { !$0.key.hasPrefix("CLAUDE") || $0.key == "CLAUDE_CONFIG_DIR" }
        // A folder without project settings.
        process.currentDirectoryURL = URL(filePath: "/")
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                do { try process.run() } catch { return continuation.resume(throwing: Failure.missing) }
                let timeout = DispatchWorkItem { process.terminate() }
                DispatchQueue.global().asyncAfter(deadline: .now() + limit, execute: timeout)
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                timeout.cancel()
                if process.terminationReason == .uncaughtSignal { return continuation.resume(throwing: Failure.timedOut) }
                guard process.terminationStatus == 0 else {
                    return continuation.resume(throwing: Failure.failed(process.terminationStatus))
                }
                continuation.resume(returning: data)
            }
        }
    }
}
