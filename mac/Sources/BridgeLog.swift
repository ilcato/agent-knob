import Foundation

/// A log with the time of each line, in ~/Library/Logs/agent-knob: `bridge.log` for the bridge and
/// `answers.log` for what was answered from the knob.
package final class BridgeLog: Sendable {
    private static let maximumBytes: UInt64 = 1_000_000

    let url: URL
    private let queue = DispatchQueue(label: "agent-knob.log")

    package init(_ name: String = "bridge") {
        url = URL.libraryDirectory.appending(path: "Logs/agent-knob/\(name).log")
    }

    var exists: Bool { FileManager.default.fileExists(atPath: url.path) }

    func write(_ line: String) {
        queue.async { [url] in
            let time = Date().formatted(
                Date.ISO8601FormatStyle(dateTimeSeparator: .space, timeZone: .current)
                    .year().month().day().time(includingFractionalSeconds: false))
            Self.append(Data("\(time) \(line)\n".utf8), to: url)
        }
    }

    /// Creates the file if it's missing, so it can be opened even before the first line.
    func prepare() {
        queue.sync { [url] in Self.append(Data(), to: url) }
    }

    private static func append(_ data: Data, to url: URL) {
        let files = FileManager.default
        if !files.fileExists(atPath: url.path) {
            // Thread titles don't end up in the log, but it stays private anyway.
            try? files.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            files.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return }
        try? handle.write(contentsOf: data)
        guard size > maximumBytes else { return }
        let previous = url.deletingPathExtension().appendingPathExtension("old.log")
        try? files.removeItem(at: previous)
        try? files.moveItem(at: url, to: previous)
    }
}
