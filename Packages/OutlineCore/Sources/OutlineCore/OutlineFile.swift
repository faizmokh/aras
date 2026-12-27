import Foundation

/// The outline as it is kept on disk: a JSON array with one object for each
/// node, the same as `JSONEncoder` makes from `[OutlineNode]`.
///
/// Reading and writing are done by hand here because the general coders take
/// several times as long on a large outline. A file this reader does not
/// follow is handed to `JSONDecoder`, which decides whether it is readable.
public enum OutlineFile {
    public static func data(for outline: Outline) -> Data {
        data(count: outline.count, forEachNode: outline.forEachNode)
    }

    static func data(count: Int, forEachNode: ((OutlineNode) -> Void) -> Void) -> Data {
        var out = ContiguousArray<UInt8>()
        out.reserveCapacity(count * 280)
        out.append(UInt8(ascii: "["))
        var isFirst = true
        forEachNode { node in
            if !isFirst { out.append(UInt8(ascii: ",")) }
            isFirst = false
            write(node, to: &out)
        }
        out.append(UInt8(ascii: "]"))
        return out.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    public static func nodes(from data: Data) throws -> [OutlineNode] {
        let quick = data.withUnsafeBytes { bytes -> [OutlineNode]? in
            var reader = Reader(bytes: bytes)
            return reader.nodes()
        }
        if let quick { return quick }
        return try JSONDecoder().decode([OutlineNode].self, from: data)
    }

    // MARK: Writing

    private static func write(_ node: OutlineNode, to out: inout ContiguousArray<UInt8>) {
        out.append(contentsOf: #"{"id":""#.utf8)
        write(node.id, to: &out)
        out.append(UInt8(ascii: "\""))
        if let parent = node.parentID {
            out.append(contentsOf: #","parentID":""#.utf8)
            write(parent, to: &out)
            out.append(UInt8(ascii: "\""))
        }
        out.append(contentsOf: #","sortKey":"#.utf8)
        write(node.sortKey, to: &out)
        out.append(contentsOf: #","text":"#.utf8)
        write(node.text, to: &out)
        out.append(contentsOf: #","note":"#.utf8)
        write(node.note, to: &out)
        out.append(contentsOf: node.kind == .task ? #","kind":"task""#.utf8 : #","kind":"bullet""#.utf8)
        out.append(contentsOf: node.isCollapsed ? #","isCollapsed":true"#.utf8 : #","isCollapsed":false"#.utf8)
        if let date = node.completedAt {
            out.append(contentsOf: #","completedAt":"#.utf8)
            write(date, to: &out)
        }
        if let date = node.dueDate {
            out.append(contentsOf: #","dueDate":"#.utf8)
            write(date, to: &out)
        }
        out.append(contentsOf: #","createdAt":"#.utf8)
        write(node.createdAt, to: &out)
        out.append(contentsOf: #","modifiedAt":"#.utf8)
        write(node.modifiedAt, to: &out)
        out.append(UInt8(ascii: "}"))
    }

    private static let hexDigits = Array("0123456789ABCDEF".utf8)

    private static func write(_ id: UUID, to out: inout ContiguousArray<UInt8>) {
        withUnsafeBytes(of: id.uuid) { bytes in
            for (index, byte) in bytes.enumerated() {
                if index == 4 || index == 6 || index == 8 || index == 10 {
                    out.append(UInt8(ascii: "-"))
                }
                out.append(hexDigits[Int(byte >> 4)])
                out.append(hexDigits[Int(byte & 15)])
            }
        }
    }

    /// Dates are seconds since the reference date, as `JSONEncoder` writes them.
    private static func write(_ date: Date, to out: inout ContiguousArray<UInt8>) {
        let seconds = date.timeIntervalSinceReferenceDate
        // JSON has no way to write a number that is not finite.
        out.append(contentsOf: (seconds.isFinite ? seconds : 0).description.utf8)
    }

    private static func write(_ string: String, to out: inout ContiguousArray<UInt8>) {
        out.append(UInt8(ascii: "\""))
        var string = string
        string.withUTF8 { bytes in
            var start = 0
            for index in bytes.indices {
                let byte = bytes[index]
                guard byte < 0x20 || byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "\\") else { continue }
                out.append(contentsOf: UnsafeBufferPointer(rebasing: bytes[start..<index]))
                start = index + 1
                switch byte {
                case UInt8(ascii: "\""): out.append(contentsOf: #"\""#.utf8)
                case UInt8(ascii: "\\"): out.append(contentsOf: #"\\"#.utf8)
                case UInt8(ascii: "\n"): out.append(contentsOf: #"\n"#.utf8)
                case UInt8(ascii: "\r"): out.append(contentsOf: #"\r"#.utf8)
                case UInt8(ascii: "\t"): out.append(contentsOf: #"\t"#.utf8)
                default:
                    out.append(contentsOf: #"\u00"#.utf8)
                    out.append(hexDigits[Int(byte >> 4)])
                    out.append(hexDigits[Int(byte & 15)])
                }
            }
            out.append(contentsOf: UnsafeBufferPointer(rebasing: bytes[start...]))
        }
        out.append(UInt8(ascii: "\""))
    }

    // MARK: Reading

    /// Reads the file as this type writes it and as `JSONEncoder` does. Any
    /// method returns `nil` on meeting something else, and the caller then
    /// gives up on the whole file.
    private struct Reader {
        let bytes: UnsafeRawBufferPointer
        var at = 0

        mutating func nodes() -> [OutlineNode]? {
            guard take(UInt8(ascii: "[")) else { return nil }
            var nodes: [OutlineNode] = []
            nodes.reserveCapacity(bytes.count / 250)
            if !take(UInt8(ascii: "]")) {
                repeat {
                    guard let node = node() else { return nil }
                    nodes.append(node)
                } while take(UInt8(ascii: ","))
                guard take(UInt8(ascii: "]")) else { return nil }
            }
            skipSpace()
            return at == bytes.count ? nodes : nil
        }

        private mutating func node() -> OutlineNode? {
            guard take(UInt8(ascii: "{")) else { return nil }
            var id: UUID?
            var parentID: UUID?
            var sortKey: String?
            var text: String?
            var note: String?
            var kind: OutlineNode.Kind?
            var isCollapsed: Bool?
            var completedAt: Date?
            var dueDate: Date?
            var createdAt: Date?
            var modifiedAt: Date?
            if !take(UInt8(ascii: "}")) {
                repeat {
                    guard let key = rawString(), take(UInt8(ascii: ":")) else { return nil }
                    // A value may be null only where the node has an optional.
                    if Self.is(key, "id") {
                        guard let value = uuid() else { return nil }
                        id = value
                    } else if Self.is(key, "parentID") {
                        if takeNull() { parentID = nil } else {
                            guard let value = uuid() else { return nil }
                            parentID = value
                        }
                    } else if Self.is(key, "sortKey") {
                        guard let value = string() else { return nil }
                        sortKey = value
                    } else if Self.is(key, "text") {
                        guard let value = string() else { return nil }
                        text = value
                    } else if Self.is(key, "note") {
                        guard let value = string() else { return nil }
                        note = value
                    } else if Self.is(key, "kind") {
                        guard let value = rawString() else { return nil }
                        if Self.is(value, "bullet") {
                            kind = .bullet
                        } else if Self.is(value, "task") {
                            kind = .task
                        } else {
                            return nil
                        }
                    } else if Self.is(key, "isCollapsed") {
                        if take(literal: "true") {
                            isCollapsed = true
                        } else if take(literal: "false") {
                            isCollapsed = false
                        } else {
                            return nil
                        }
                    } else if Self.is(key, "completedAt") {
                        if takeNull() { completedAt = nil } else {
                            guard let value = date() else { return nil }
                            completedAt = value
                        }
                    } else if Self.is(key, "dueDate") {
                        if takeNull() { dueDate = nil } else {
                            guard let value = date() else { return nil }
                            dueDate = value
                        }
                    } else if Self.is(key, "createdAt") {
                        guard let value = date() else { return nil }
                        createdAt = value
                    } else if Self.is(key, "modifiedAt") {
                        guard let value = date() else { return nil }
                        modifiedAt = value
                    } else {
                        return nil
                    }
                } while take(UInt8(ascii: ","))
                guard take(UInt8(ascii: "}")) else { return nil }
            }
            guard let id, let sortKey, let text, let note, let kind, let isCollapsed,
                  let createdAt, let modifiedAt else { return nil }
            return OutlineNode(
                id: id, parentID: parentID, sortKey: sortKey, text: text, note: note, kind: kind,
                isCollapsed: isCollapsed, completedAt: completedAt, dueDate: dueDate,
                createdAt: createdAt, modifiedAt: modifiedAt
            )
        }

        private static func `is`(_ slice: Slice<UnsafeRawBufferPointer>, _ literal: StaticString) -> Bool {
            let count = literal.utf8CodeUnitCount
            guard slice.count == count else { return false }
            return count == 0 || memcmp(slice.base.baseAddress! + slice.startIndex, literal.utf8Start, count) == 0
        }

        private mutating func skipSpace() {
            while at < bytes.count {
                switch bytes[at] {
                case 0x20, 0x0A, 0x0D, 0x09: at += 1
                default: return
                }
            }
        }

        /// Steps over `byte` if it is next, after any space.
        private mutating func take(_ byte: UInt8) -> Bool {
            skipSpace()
            guard at < bytes.count, bytes[at] == byte else { return false }
            at += 1
            return true
        }

        private mutating func take(literal: StaticString) -> Bool {
            skipSpace()
            let count = literal.utf8CodeUnitCount
            guard at + count <= bytes.count,
                  memcmp(bytes.baseAddress! + at, literal.utf8Start, count) == 0 else { return false }
            at += count
            return true
        }

        private mutating func takeNull() -> Bool {
            take(literal: "null")
        }

        /// The bytes between the quotes of a string that has no escapes in it.
        private mutating func rawString() -> Slice<UnsafeRawBufferPointer>? {
            guard take(UInt8(ascii: "\"")) else { return nil }
            let start = at
            while at < bytes.count {
                let byte = bytes[at]
                if byte == UInt8(ascii: "\"") {
                    at += 1
                    return bytes[start..<at - 1]
                }
                guard byte != UInt8(ascii: "\\"), byte >= 0x20 else { return nil }
                at += 1
            }
            return nil
        }

        private mutating func string() -> String? {
            guard take(UInt8(ascii: "\"")) else { return nil }
            var start = at
            // Only a string with an escape in it is built up piece by piece.
            var pieces: [UInt8]?
            while at < bytes.count {
                let byte = bytes[at]
                if byte == UInt8(ascii: "\"") {
                    defer { at += 1 }
                    guard var built = pieces else {
                        return String(validating: UnsafeRawBufferPointer(rebasing: bytes[start..<at]), as: UTF8.self)
                    }
                    built.append(contentsOf: bytes[start..<at])
                    return String(validating: built, as: UTF8.self)
                }
                guard byte >= 0x20 else { return nil }
                guard byte == UInt8(ascii: "\\") else {
                    at += 1
                    continue
                }
                var built = pieces ?? []
                built.append(contentsOf: bytes[start..<at])
                guard at + 1 < bytes.count else { return nil }
                let escape = bytes[at + 1]
                at += 2
                switch escape {
                case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): built.append(escape)
                case UInt8(ascii: "n"): built.append(0x0A)
                case UInt8(ascii: "r"): built.append(0x0D)
                case UInt8(ascii: "t"): built.append(0x09)
                case UInt8(ascii: "b"): built.append(0x08)
                case UInt8(ascii: "f"): built.append(0x0C)
                case UInt8(ascii: "u"):
                    guard var value = hex4() else { return nil }
                    if value >= 0xD800, value < 0xDC00 {
                        // The first half of a pair, which the second must follow.
                        guard at + 1 < bytes.count, bytes[at] == UInt8(ascii: "\\"), bytes[at + 1] == UInt8(ascii: "u") else {
                            return nil
                        }
                        at += 2
                        guard let low = hex4(), low >= 0xDC00, low < 0xE000 else { return nil }
                        value = 0x10000 + (value - 0xD800) << 10 + (low - 0xDC00)
                    }
                    guard let scalar = Unicode.Scalar(value) else { return nil }
                    built.append(contentsOf: String(Character(scalar)).utf8)
                default:
                    return nil
                }
                pieces = built
                start = at
            }
            return nil
        }

        private mutating func hex4() -> UInt32? {
            guard at + 4 <= bytes.count else { return nil }
            var value: UInt32 = 0
            for _ in 0..<4 {
                guard let digit = Self.hexValue(bytes[at]) else { return nil }
                value = value << 4 | UInt32(digit)
                at += 1
            }
            return value
        }

        private static func hexValue(_ byte: UInt8) -> UInt8? {
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
            case UInt8(ascii: "A")...UInt8(ascii: "F"): byte - UInt8(ascii: "A") + 10
            case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
            default: nil
            }
        }

        private mutating func uuid() -> UUID? {
            guard let text = rawString(), text.count == 36 else { return nil }
            var value: uuid_t = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
            var from = text.base.baseAddress!.assumingMemoryBound(to: UInt8.self) + text.startIndex
            let isValid = withUnsafeMutableBytes(of: &value) { out -> Bool in
                for index in 0..<16 {
                    if index == 4 || index == 6 || index == 8 || index == 10 {
                        guard from.pointee == UInt8(ascii: "-") else { return false }
                        from += 1
                    }
                    guard let high = Self.hexValue(from[0]), let low = Self.hexValue(from[1]) else {
                        return false
                    }
                    out[index] = high << 4 | low
                    from += 2
                }
                return true
            }
            return isValid ? UUID(uuid: value) : nil
        }

        private mutating func date() -> Date? {
            skipSpace()
            let start = at
            while at < bytes.count {
                switch bytes[at] {
                case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "+"),
                     UInt8(ascii: "."), UInt8(ascii: "e"), UInt8(ascii: "E"):
                    at += 1
                    continue
                default:
                    break
                }
                break
            }
            guard at > start,
                  let seconds = Double(String(decoding: bytes[start..<at], as: UTF8.self)) else { return nil }
            return Date(timeIntervalSinceReferenceDate: seconds)
        }
    }
}
