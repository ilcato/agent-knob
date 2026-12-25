import Foundation

/// Adds and removes an element in a JSON file of the user without touching the rest: spaces, order of the
/// fields and way of writing the values stay as they were. It doesn't change a file that it doesn't fully
/// understand.
struct JSONEditor {
    enum Failure: Error {
        /// It isn't JSON, or it has two fields with the same name.
        case unreadable
        /// There is something else where the element should go.
        case unexpected
    }

    indirect enum Node {
        case object([Member], Range<Int>)
        case list([Node], Range<Int>)
        /// A text, a number, true, false or null, as it is written.
        case scalar(Range<Int>)

        var range: Range<Int> {
            switch self {
            case .object(_, let range), .list(_, let range), .scalar(let range): range
            }
        }
    }

    struct Member {
        let name: String
        /// From the name to the end of the value.
        let range: Range<Int>
        let value: Node
    }

    private(set) var bytes: [UInt8]
    private(set) var root: Node

    init(_ text: Data) throws(Failure) {
        // An empty file counts as an empty object.
        let isEmpty = text.allSatisfy(Self.isSpace)
        bytes = isEmpty ? Array("{}\n".utf8) : Array(text)
        root = try Self.parse(bytes)
        guard case .object = root else { throw .unexpected }
    }

    var data: Data { Data(bytes) }

    /// The elements of the list at that position; empty if there isn't one.
    func elements(at path: [String]) throws(Failure) -> [Data] {
        guard let node = try node(at: path) else { return [] }
        guard case .list(let nodes, _) = node else { throw .unexpected }
        return nodes.map { Data(bytes[$0.range]) }
    }

    /// Adds an element at the end of the list at that position. Creates what is missing to get there.
    mutating func append(_ element: Data, at path: [String]) throws(Failure) {
        _ = try Self.parse(Array(element))
        let before = try elements(at: path)
        var depth = 0
        var parent = root
        // As far as the path already exists.
        while depth < path.count, case .object(let members, _) = parent,
            let next = members.first(where: { $0.name == path[depth] })?.value
        {
            parent = next
            depth += 1
        }
        let missing = Array(path[depth...])
        let isPretty = bytes.contains(UInt8(ascii: "\n")) && !(isCompact(root))
        let indent = isPretty ? indentation() : nil
        let position: Int
        let items: [Range<Int>]
        switch parent {
        case .object(let members, let range):
            guard !missing.isEmpty else { throw .unexpected }
            (position, items) = (range.lowerBound, members.map(\.range))
        case .list(let nodes, let range):
            guard missing.isEmpty else { throw .unexpected }
            (position, items) = (range.lowerBound, nodes.map(\.range))
        case .scalar: throw .unexpected
        }
        var text = Self.format(element, indent: indent, level: depth + 1 + missing.count)
        for (offset, name) in missing.enumerated().reversed() {
            // The list the element goes in, then the objects that contain it.
            let isInnermost = offset == missing.count - 1
            text = isInnermost ? Self.wrap(text, "[", "]", indent, level: depth + 1 + offset) : text
            text = "\(Self.quoted(name)):\(indent == nil ? "" : " ")\(text)"
            if offset > 0 { text = Self.wrap(text, "{", "}", indent, level: depth + offset) }
        }
        let line = indent.map { "\n" + String(repeating: $0, count: depth + 1) } ?? ""
        if let last = items.last {
            bytes.insert(contentsOf: Array(",\(line)\(text)".utf8), at: last.upperBound)
        } else {
            let end = indent.map { "\n" + String(repeating: $0, count: depth) } ?? ""
            // Between the brackets there were at most some spaces.
            bytes.replaceSubrange(position + 1..<parent.range.upperBound - 1, with: Array("\(line)\(text)\(end)".utf8))
        }
        root = try Self.parse(bytes)
        guard try elements(at: path).count == before.count + 1 else { throw .unexpected }
    }

    /// Removes the elements of the list that satisfy the condition, and the list and what contains it if
    /// they are left empty. Says whether it removed any.
    @discardableResult
    mutating func remove(at path: [String], where isWanted: (Data) -> Bool) throws(Failure) -> Bool {
        var hasRemoved = false
        while case .list(let nodes, _) = try node(at: path),
            let index = nodes.firstIndex(where: { isWanted(Data(bytes[$0.range])) })
        {
            cut(index, of: nodes.map(\.range))
            root = try Self.parse(bytes)
            hasRemoved = true
        }
        guard hasRemoved else { return false }
        for depth in stride(from: path.count, to: 0, by: -1) {
            guard let container = try node(at: Array(path[..<depth])) else { break }
            let isEmpty =
                switch container {
                case .object(let members, _): members.isEmpty
                case .list(let nodes, _): nodes.isEmpty
                case .scalar: false
                }
            guard isEmpty, case .object(let siblings, _) = try node(at: Array(path[..<(depth - 1)])),
                let index = siblings.firstIndex(where: { $0.name == path[depth - 1] })
            else { break }
            cut(index, of: siblings.map(\.range))
            root = try Self.parse(bytes)
        }
        return true
    }

    /// Removes an entry with the comma and the spaces that separate it from the others.
    private mutating func cut(_ index: Int, of items: [Range<Int>]) {
        if index > 0 {
            bytes.removeSubrange(items[index - 1].upperBound..<items[index].upperBound)
        } else if items.count > 1 {
            bytes.removeSubrange(items[0].lowerBound..<items[1].lowerBound)
        } else {
            var (start, end) = (items[0].lowerBound, items[0].upperBound)
            while Self.isSpace(bytes[start - 1]) { start -= 1 }
            while Self.isSpace(bytes[end]) { end += 1 }
            bytes.removeSubrange(start..<end)
        }
    }

    private func node(at path: [String]) throws(Failure) -> Node? {
        var node = root
        for name in path {
            guard case .object(let members, _) = node else { throw .unexpected }
            guard let next = members.first(where: { $0.name == name })?.value else { return nil }
            node = next
        }
        return node
    }

    // MARK: How it is written

    /// An object with some entries, all on the same line as the bracket.
    private func isCompact(_ node: Node) -> Bool {
        guard case .object(let members, let range) = node, let first = members.first else { return false }
        return !bytes[range.lowerBound..<first.range.lowerBound].contains(UInt8(ascii: "\n"))
    }

    /// The spaces before the first entry; two if there isn't any entry.
    private func indentation() -> String {
        guard case .object(let members, let range) = root, let first = members.first,
            let newline = bytes[range.lowerBound..<first.range.lowerBound].lastIndex(of: UInt8(ascii: "\n"))
        else { return "  " }
        return String(decoding: bytes[(newline + 1)..<first.range.lowerBound], as: UTF8.self)
    }

    private static func wrap(_ text: String, _ open: String, _ close: String, _ indent: String?, level: Int) -> String {
        guard let indent else { return open + text + close }
        return "\(open)\n\(String(repeating: indent, count: level + 1))\(text)\n\(String(repeating: indent, count: level))\(close)"
    }

    /// Rewrites the element with that indentation; nil for a single line.
    static func format(_ element: Data, indent: String?, level: Int = 0) -> String {
        guard let node = try? parse(Array(element)) else { return "" }
        return write(node, Array(element), indent, level)
    }

    private static func write(_ node: Node, _ bytes: [UInt8], _ indent: String?, _ level: Int) -> String {
        let parts: [String]
        let brackets: (String, String)
        switch node {
        case .scalar(let range): return String(decoding: bytes[range], as: UTF8.self)
        case .object(let members, _):
            brackets = ("{", "}")
            parts = members.map {
                "\(quoted($0.name)):\(indent == nil ? "" : " ")\(write($0.value, bytes, indent, level + 1))"
            }
        case .list(let nodes, _):
            brackets = ("[", "]")
            parts = nodes.map { write($0, bytes, indent, level + 1) }
        }
        guard !parts.isEmpty else { return brackets.0 + brackets.1 }
        let line = indent.map { "\n" + String(repeating: $0, count: level + 1) } ?? ""
        return wrap(parts.joined(separator: ",\(line)"), brackets.0, brackets.1, indent, level: level)
    }

    static func quoted(_ text: String) -> String {
        (try? JSONText.encode(text)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
    }

    // MARK: Reading

    private static func isSpace(_ byte: UInt8) -> Bool { [0x20, 0x09, 0x0A, 0x0D].contains(byte) }

    /// `JSONSerialization` says whether it is JSON; here the code only looks for where each value begins and
    /// where it ends.
    private static func parse(_ bytes: [UInt8]) throws(Failure) -> Node {
        guard (try? JSONSerialization.jsonObject(with: Data(bytes), options: .fragmentsAllowed)) != nil else {
            throw .unreadable
        }
        var index = 0
        let node = try parseValue(bytes, &index)
        skipSpaces(bytes, &index)
        guard index == bytes.count else { throw .unreadable }
        return node
    }

    private static func skipSpaces(_ bytes: [UInt8], _ index: inout Int) {
        while index < bytes.count, isSpace(bytes[index]) { index += 1 }
    }

    private static func parseValue(_ bytes: [UInt8], _ index: inout Int) throws(Failure) -> Node {
        skipSpaces(bytes, &index)
        let start = index
        guard index < bytes.count else { throw .unreadable }
        switch bytes[index] {
        case UInt8(ascii: "{"):
            var members: [Member] = []
            index += 1
            while try !isClosed(bytes, &index, by: "}", isFirst: members.isEmpty) {
                let start = index
                try skipText(bytes, &index)
                guard let name = try? JSONDecoder().decode(String.self, from: Data(bytes[start..<index])),
                    // Of two fields with the same name, nobody knows which one is valid.
                    !members.contains(where: { $0.name == name })
                else { throw .unreadable }
                skipSpaces(bytes, &index)
                guard index < bytes.count, bytes[index] == UInt8(ascii: ":") else { throw .unreadable }
                index += 1
                let value = try parseValue(bytes, &index)
                members.append(Member(name: name, range: start..<index, value: value))
            }
            return .object(members, start..<index)
        case UInt8(ascii: "["):
            var nodes: [Node] = []
            index += 1
            while try !isClosed(bytes, &index, by: "]", isFirst: nodes.isEmpty) { nodes.append(try parseValue(bytes, &index)) }
            return .list(nodes, start..<index)
        case UInt8(ascii: "\""):
            try skipText(bytes, &index)
            return .scalar(start..<index)
        default:
            while index < bytes.count, !isSpace(bytes[index]), !",]}".utf8.contains(bytes[index]) { index += 1 }
            guard index > start else { throw .unreadable }
            return .scalar(start..<index)
        }
    }

    /// Moves past the comma before the next entry, or past the closing bracket.
    private static func isClosed(
        _ bytes: [UInt8], _ index: inout Int, by bracket: Unicode.Scalar, isFirst: Bool
    ) throws(Failure) -> Bool {
        skipSpaces(bytes, &index)
        guard index < bytes.count else { throw .unreadable }
        if bytes[index] == UInt8(ascii: bracket) {
            index += 1
            return true
        }
        guard !isFirst else { return false }
        guard bytes[index] == UInt8(ascii: ",") else { throw .unreadable }
        index += 1
        skipSpaces(bytes, &index)
        return false
    }

    private static func skipText(_ bytes: [UInt8], _ index: inout Int) throws(Failure) {
        guard index < bytes.count, bytes[index] == UInt8(ascii: "\"") else { throw .unreadable }
        index += 1
        while index < bytes.count, bytes[index] != UInt8(ascii: "\"") { index += bytes[index] == UInt8(ascii: "\\") ? 2 : 1 }
        guard index < bytes.count else { throw .unreadable }
        index += 1
    }
}
