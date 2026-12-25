import Foundation

/// One end of a local socket, with none of the rules of those who really use it: to imitate a stuck program.
final class RawSocket: Sendable {
    private let file: Int32
    private let path: String?

    private init(_ file: Int32, _ path: String?) { (self.file, self.path) = (file, path) }

    deinit {
        close(file)
        if let path { unlink(path) }
    }

    private static func open(_ path: String, _ use: (Int32, UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32? {
        #if canImport(Glibc)
            let file = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        #else
            let file = socket(AF_UNIX, SOCK_STREAM, 0)
        #endif
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        let isOpen = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { use(file, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0 }
        }
        return isOpen ? file : nil
    }

    /// Connects, like a hook.
    static func connected(to path: String) -> RawSocket? {
        open(path) { connect($0, $1, $2) }.map { RawSocket($0, nil) }
    }

    /// Listens, like the bridge: until `accepted` is called nobody reads.
    static func listening() -> (socket: RawSocket, path: String)? {
        let path = URL.temporaryDirectory.appending(path: "ak-\(UUID().uuidString.prefix(8)).sock").path
        guard let file = open(path, { bind($0, $1, $2) }), listen(file, 16) == 0 else { return nil }
        return (RawSocket(file, path), path)
    }

    func accepted() -> RawSocket { RawSocket(accept(file, nil, nil), nil) }

    func send(_ text: String) {
        let bytes = Array(text.utf8)
        _ = write(file, bytes, bytes.count)
    }

    /// What has arrived so far.
    func receive() -> String {
        var bytes = [UInt8](repeating: 0, count: 65536)
        return String(decoding: bytes[..<max(0, read(file, &bytes, bytes.count))], as: UTF8.self)
    }
}
