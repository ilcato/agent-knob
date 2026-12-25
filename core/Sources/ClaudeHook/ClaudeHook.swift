import Foundation

#if canImport(Glibc)
    import Glibc
#endif

/// The program that Claude Code runs with the `PermissionRequest` hook: it takes the request to the bridge and waits
/// for the knob's answer. Meanwhile the dialog in the terminal stays open, and the first answer counts.
///
/// When in doubt it exits at once without saying anything, and for Claude Code it is as if the hook were not there.
///
/// The two sides exchange one line at a time, sometimes followed by a text of the indicated length:
/// - to the bridge `ask <bytes>` with Claude Code's data, and at the end `done` if it delivered the decision;
/// - to the hook `wait` if the request can appear on the knob, `release` if it must exit without deciding,
///   `print <bytes> <expiry>` with the decision to give Claude Code. After the expiry, in epoch milliseconds, it is
///   no longer valid: the bridge has already told the user that the confirmation is missing.
public enum ClaudeHook {
    /// The program's name: the app uses it to find its line again in the Claude Code settings.
    public static let programName = "agent-knob-claude-hook"

    /// How long it waits for the bridge to show up, in milliseconds.
    private static let greetingLimit = 1000.0
    /// For a subagent Claude Code opens the dialog only when the hook has finished: waiting would delay it. The
    /// bridge replies at once; if the other side closed without listening to it, macOS would throw the message away.
    private static let subagentLimit = 300.0
    /// Where Claude Code asks without waiting for the hook to finish, and closes the question if the hook answers: in
    /// the terminals and in the Claude desktop app.
    private static let entrypoints: Set = ["cli", "claude-desktop"]

    /// Epoch milliseconds.
    fileprivate static func now() -> Double { Date().timeIntervalSince1970 * 1000 }

    /// - Parameter socket: where the bridge listens.
    /// - Returns: the exit code, always 0: any other would look like an error of the hook.
    public static func run(
        socket: String, environment: [String: String] = ProcessInfo.processInfo.environment,
        input: FileHandle = .standardInput, output: FileHandle = .standardOutput
    ) -> Int32 {
        // First of all, read what Claude Code sends: closing without doing so would look like an error.
        let data = (try? input.readToEnd()) ?? Data()
        // Sessions started by another program, like T3, ask there.
        guard let entrypoint = environment["CLAUDE_CODE_ENTRYPOINT"], entrypoints.contains(entrypoint) else { return 0 }
        guard let fields = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let bridge = Connection(socket)
        else { return 0 }
        defer { bridge.close() }
        let isSubagent = fields["agent_id"] != nil
        // There is one limit for everything: a stuck bridge can stop reading halfway through the request.
        let limit = now() + (isSubagent ? subagentLimit : greetingLimit)
        guard bridge.send("ask \(data.count)\n", data, before: limit), bridge.readLine(before: limit) == "wait",
            !isSubagent
        else { return 0 }
        guard let reply = bridge.readLine(before: nil)?.split(separator: " "), reply.first == "print", reply.count == 3,
            let count = Int(reply[1]), let expiry = Double(reply[2]), let decision = bridge.read(count, before: now() + 1000),
            now() < expiry
        else { return 0 }
        guard (try? output.write(contentsOf: decision)) != nil else { return 0 }
        try? output.close()
        _ = bridge.send("done\n", before: now() + 1000)
        return 0
    }

    /// A local socket, without libraries.
    private final class Connection {
        private let file: Int32
        private var buffer = Data()

        init?(_ path: String) {
            #if canImport(Glibc)
                file = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
            #else
                file = socket(AF_UNIX, SOCK_STREAM, 0)
            #endif
            guard file >= 0 else { return nil }
            // If the bridge closes while we are writing, the hook must not die.
            signal(SIGPIPE, SIG_IGN)
            // Only `wait` does the waiting, and it has a limit.
            _ = fcntl(file, F_SETFL, fcntl(file, F_GETFL) | O_NONBLOCK)
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            let bytes = Array(path.utf8)
            let isConnected = withUnsafeMutableBytes(of: &address.sun_path) { target in
                guard bytes.count < target.count else { return false }
                target.copyBytes(from: bytes)
                return true
            } && withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(file, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
                }
            }
            guard isConnected else {
                close()
                return nil
            }
        }

        func close() {
            #if canImport(Glibc)
                _ = Glibc.close(file)
            #else
                _ = Darwin.close(file)
            #endif
        }

        func send(_ line: String, _ data: Data = Data(), before limit: Double) -> Bool {
            var rest = Data(line.utf8) + data
            while !rest.isEmpty {
                let count = rest.withUnsafeBytes { write(file, $0.baseAddress, $0.count) }
                if count > 0 {
                    rest = Data(rest.dropFirst(count))
                } else {
                    guard count < 0, errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR,
                        wait(for: POLLOUT, before: limit)
                    else { return false }
                }
            }
            return true
        }

        /// - Parameter limit: nil to wait as long as needed.
        func readLine(before limit: Double?) -> String? {
            while true {
                if let end = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                    let line = String(decoding: buffer[..<end], as: UTF8.self)
                    buffer = Data(buffer[(end + 1)...])
                    return line
                }
                guard receive(before: limit) else { return nil }
            }
        }

        func read(_ count: Int, before limit: Double) -> Data? {
            while buffer.count < count { guard receive(before: limit) else { return nil } }
            return Data(buffer.prefix(count))
        }

        private func receive(before limit: Double?) -> Bool {
            guard wait(for: POLLIN, before: limit) else { return false }
            var bytes = [UInt8](repeating: 0, count: 65536)
            let count = Foundation.read(file, &bytes, bytes.count)
            guard count > 0 else { return false }
            buffer.append(contentsOf: bytes[..<count])
            return true
        }

        private func wait(for event: Int32, before limit: Double?) -> Bool {
            var wanted = pollfd(fd: file, events: Int16(event), revents: 0)
            guard let limit else { return poll(&wanted, 1, -1) > 0 }
            let rest = limit - ClaudeHook.now()
            return rest > 0 && poll(&wanted, 1, Int32(rest.rounded(.up))) > 0
        }
    }
}
