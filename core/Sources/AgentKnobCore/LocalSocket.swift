import Foundation
import NIOCore

/// The local socket of a program of the user.
enum LocalSocket {
    /// The real path, if the one given is a link: it can be shorter, and a socket can't exceed about a
    /// hundred characters. A socket that belongs to another user of the computer isn't the program's.
    static func resolve(_ path: String) throws(LocalSocketError) -> String {
        let files = FileManager.default
        // The link can stay there after the program has closed.
        let target = try? files.destinationOfSymbolicLink(atPath: path)
        let real = target.map { URL(filePath: $0, relativeTo: URL(filePath: path).deletingLastPathComponent()).path } ?? path
        guard let owner = try? files.attributesOfItem(atPath: real)[.ownerAccountID] as? NSNumber else {
            throw .notRunning
        }
        guard owner.uint32Value == getuid() else { throw .refused("the socket belongs to another user") }
        return real
    }

    /// The socket isn't there, or it stayed there after the program closed.
    static func isAbsent(_ error: IOError) -> Bool {
        error.errnoCode == ENOENT || error.errnoCode == ECONNREFUSED
    }
}

enum LocalSocketError: Error, CustomStringConvertible {
    /// The program isn't installed, or it is off.
    case notRunning
    case incompatible(String)
    case refused(String)
    case closed

    var description: String {
        switch self {
        case .notRunning: "it is not running"
        case .incompatible(let reason): "it uses a version of the protocol that the bridge doesn't know (\(reason))"
        case .refused(let reason): "connection refused (\(reason))"
        case .closed: "it closed the connection"
        }
    }

    /// What a connection that ended like this says about the source.
    static func state(after error: any Error) -> SourceState {
        switch error {
        case LocalSocketError.notRunning: .notRunning
        case LocalSocketError.incompatible, is DecodingError: .incompatible
        default: .offline
        }
    }

    /// An error for the log, without the data received.
    static func describe(_ error: any Error) -> String {
        switch error {
        case let error as LocalSocketError: error.description
        case let error as WebSocketConnection.OpenError: error.description
        case is DecodingError: "it sent data that the bridge doesn't recognize"
        default: "connection interrupted (\(type(of: error)))"
        }
    }
}
