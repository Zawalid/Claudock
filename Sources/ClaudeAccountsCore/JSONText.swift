import Foundation

// Editing Claude's JSON files as text. Reading a document into dictionaries and writing it out again would reorder
// keys and reformat numbers, so only the bytes of what changes are replaced here.

enum KeyCollision {
    /// The renamed member takes the place of the one already under its new name.
    case replaceExisting
    /// The one already there stays, and so does the old one, untouched.
    case keepExisting
}

/// A member taken out because a renamed one took its name.
struct RemovedMember: Equatable {
    var path: [String]
    var key: String
    var raw: String
}

enum JSONTextError: Error, Equatable {
    case notJSON
    case noSuchPlace([String])
}

struct JSONText {
    /// A string that a rename wrote: a value at `path`, or the key that ends it. Keys are the new ones, and every
    /// element of an array is in one place, since what is added later moves the rest along.
    struct Place: Hashable {
        var path: [String]
        var isKey: Bool
        var value: String
    }

    private indirect enum Kind {
        case object([Member])
        case array([Node])
        case string(String?)
        case other
    }

    private struct Node {
        var range: Range<Int>
        var kind: Kind
    }

    private struct Member {
        var keyRange: Range<Int>
        var key: String
        var value: Node
    }

    private let bytes: [UInt8]
    private let root: Node

    /// Refuses anything that is not exactly one JSON value.
    init(_ data: Data) throws {
        let bytes = [UInt8](data)
        var parser = Parser(bytes: bytes)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { parser.at = 3 }
        parser.space()
        let root = try parser.value(depth: 0)
        parser.space()
        guard parser.at == bytes.count else { throw JSONTextError.notJSON }
        self.bytes = bytes
        self.root = root
    }

    // MARK: Renaming

    func rewriting(
        _ mapping: PathMapping, collisions: KeyCollision, only: [Place]? = nil
    ) -> (data: Data, changed: Int, removed: [RemovedMember], places: [Place], skipped: [RemovedMember]) {
        var edits: [(range: Range<Int>, text: [UInt8])] = []
        var removed: [RemovedMember] = []
        var skipped: [RemovedMember] = []
        var places: [Place] = []
        var changed = 0
        // With `only`, each place may be changed as many times as it was written.
        var budget = only.map { Dictionary($0.map { ($0, 1) }, uniquingKeysWith: +) }
        func allowed(_ place: Place) -> Bool {
            guard budget != nil else { return true }
            guard let left = budget?[place], left > 0 else { return false }
            budget?[place] = left - 1
            return true
        }

        // `path` finds a member in the document. `shape` names a place as the document has it, `renamed` as it
        // will be.
        func walk(_ node: Node, path: [String], shape: [String], renamed: [String]) {
            switch node.kind {
            case .string(let value):
                if let value, let new = mapping.map(value), allowed(Place(path: shape, isKey: false, value: value)) {
                    edits.append((node.range, Self.encoded(new)))
                    places.append(Place(path: renamed, isKey: false, value: new))
                    changed += 1
                }
            case .array(let elements):
                for (index, element) in elements.enumerated() {
                    walk(element, path: path + [String(index)], shape: shape + ["[]"], renamed: renamed + ["[]"])
                }
            case .object(let members):
                var dropped: Set<Int> = []
                var untouched: Set<Int> = []
                // Again until nothing changes: a name that stays where it is can keep another from taking it.
                var settled = false
                while !settled {
                    settled = true
                    for (index, member) in members.enumerated() where !untouched.contains(index) && !dropped.contains(index) {
                        // One that is itself being renamed leaves its name free, as when two folders trade names.
                        guard only == nil, let new = mapping.map(member.key),
                              let taken = members.firstIndex(where: { $0.key == new }), taken != index,
                              untouched.contains(taken) || (mapping.map(members[taken].key).map({ $0 == members[taken].key }) ?? true)
                        else { continue }
                        switch collisions {
                        case .replaceExisting:
                            dropped.insert(taken)
                            removed.append(RemovedMember(path: path, key: new, raw: text(members[taken].value.range)))
                        case .keepExisting:
                            untouched.insert(index)
                            skipped.append(RemovedMember(path: path, key: new, raw: text(member.value.range)))
                        }
                        settled = false
                    }
                    if collisions == .replaceExisting { break }
                }
                edits += removals(of: dropped, in: members.map { $0.keyRange.lowerBound..<$0.value.range.upperBound }).map { ($0, []) }
                changed += dropped.count
                for (index, member) in members.enumerated() where !dropped.contains(index) && !untouched.contains(index) {
                    var key = member.key
                    if let new = mapping.map(member.key), allowed(Place(path: shape + [member.key], isKey: true, value: member.key)) {
                        edits.append((member.keyRange, Self.encoded(new)))
                        key = new
                        places.append(Place(path: renamed + [new], isKey: true, value: new))
                        changed += 1
                    }
                    walk(member.value, path: path + [member.key], shape: shape + [member.key], renamed: renamed + [key])
                }
            case .other:
                break
            }
        }

        walk(root, path: [], shape: [], renamed: [])
        var out = bytes
        for edit in edits.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
            out.replaceSubrange(edit.range, with: edit.text)
        }
        // A replaced member counts once, as the renamed key.
        return (Data(out), changed - removed.count, removed, places, skipped)
    }

    // MARK: Looking

    /// The text of the value at `path`.
    func value(at path: [String]) -> String? {
        (try? node(at: path)).map { text($0.range) }
    }

    /// The text of each element of the array at `path`.
    func elements(at path: [String]) -> [String]? {
        guard let node = try? node(at: path), case .array(let elements) = node.kind else { return nil }
        return elements.map { text($0.range) }
    }

    /// The members of the object at `path`, with the text of their values.
    func members(at path: [String]) -> [(key: String, raw: String)]? {
        guard let node = try? node(at: path), case .object(let members) = node.kind else { return nil }
        return members.map { ($0.key, text($0.value.range)) }
    }

    /// The spans to cut so that the members at `dropped` go, with their commas.
    private func removals(of dropped: Set<Int>, in spans: [Range<Int>]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var index = 0
        while index < spans.count {
            guard dropped.contains(index) else { index += 1; continue }
            var last = index
            while dropped.contains(last + 1) { last += 1 }
            if last + 1 < spans.count {
                out.append(spans[index].lowerBound..<spans[last + 1].lowerBound)
            } else if index > 0 {
                out.append(spans[index - 1].upperBound..<spans[last].upperBound)
            } else {
                out.append(spans[index].lowerBound..<spans[last].upperBound)
            }
            index = last + 1
        }
        return out
    }

    // MARK: Adding and removing

    /// The document with `raw` added at the end of the object (with `key`) or array (without) at `path`, spaced
    /// like the one before it.
    func adding(_ raw: String, key: String?, at path: [String]) throws -> Data {
        let container = try node(at: path)
        let spans = try self.spans(of: container, keyed: key != nil, path: path)
        var colon: [UInt8] = [UInt8(ascii: ":")]
        if case .object(let members) = container.kind, let last = members.last {
            colon = Array(bytes[last.keyRange.upperBound..<last.value.range.lowerBound])
        }
        var item = [UInt8]()
        if let key { item += Self.encoded(key) + colon }
        item += Array(raw.utf8)
        var out = bytes
        if let last = spans.last {
            var lead = last.lowerBound
            while lead > 0, Self.isSpace(bytes[lead - 1]) { lead -= 1 }
            out.insert(contentsOf: [UInt8(ascii: ",")] + bytes[lead..<last.lowerBound] + item, at: last.upperBound)
        } else {
            out.insert(contentsOf: item, at: container.range.lowerBound + 1)
        }
        return Data(out)
    }

    /// The document without the member `key` (or the element) whose text is `raw`. Unchanged when it is not there
    /// or has been edited since.
    func removing(_ raw: String, key: String?, at path: [String]) throws -> Data {
        let container = try node(at: path)
        let spans = try self.spans(of: container, keyed: key != nil, path: path)
        let index: Int?
        if case .object(let members) = container.kind, let key {
            index = members.firstIndex { $0.key == key && text($0.value.range) == raw }
        } else if case .array(let elements) = container.kind {
            index = elements.firstIndex { text($0.range) == raw }
        } else {
            index = nil
        }
        guard let index else { return Data(bytes) }
        var out = bytes
        if spans.count == 1 {
            out.removeSubrange(container.range.lowerBound + 1..<container.range.upperBound - 1)
        } else {
            for range in removals(of: [index], in: spans).reversed() { out.removeSubrange(range) }
        }
        return Data(out)
    }

    private func node(at path: [String]) throws -> Node {
        var node = root
        for step in path {
            if case .object(let members) = node.kind, let member = members.last(where: { $0.key == step }) {
                node = member.value
            } else if case .array(let elements) = node.kind, let index = Int(step), elements.indices.contains(index) {
                node = elements[index]
            } else {
                throw JSONTextError.noSuchPlace(path)
            }
        }
        return node
    }

    private func spans(of container: Node, keyed: Bool, path: [String]) throws -> [Range<Int>] {
        switch container.kind {
        case .object(let members) where keyed: members.map { $0.keyRange.lowerBound..<$0.value.range.upperBound }
        case .array(let elements) where !keyed: elements.map(\.range)
        default: throw JSONTextError.noSuchPlace(path)
        }
    }

    // MARK: Text

    private func text(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }

    private static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 }

    static func encoded(_ string: String) -> [UInt8] {
        var out: [UInt8] = [UInt8(ascii: "\"")]
        for byte in string.utf8 {
            switch byte {
            case UInt8(ascii: "\""), UInt8(ascii: "\\"): out += [UInt8(ascii: "\\"), byte]
            case 0x0A: out += Array("\\n".utf8)
            case 0x0D: out += Array("\\r".utf8)
            case 0x09: out += Array("\\t".utf8)
            case 0..<0x20: out += Array(String(format: "\\u%04x", byte).utf8)
            default: out.append(byte)
            }
        }
        out.append(UInt8(ascii: "\""))
        return out
    }

    // MARK: Reading

    private struct Parser {
        let bytes: [UInt8]
        var at = 0

        mutating func space() {
            while at < bytes.count, JSONText.isSpace(bytes[at]) { at += 1 }
        }

        private mutating func take(_ character: Character) -> Bool {
            guard at < bytes.count, bytes[at] == character.asciiValue else { return false }
            at += 1
            return true
        }

        mutating func value(depth: Int) throws -> Node {
            guard depth < 512, at < bytes.count else { throw JSONTextError.notJSON }
            let start = at
            if take("{") {
                var members: [Member] = []
                space()
                if !take("}") {
                    repeat {
                        space()
                        let keyStart = at
                        guard let key = try string() else { throw JSONTextError.notJSON }
                        let keyRange = keyStart..<at
                        space()
                        guard take(":") else { throw JSONTextError.notJSON }
                        space()
                        members.append(Member(keyRange: keyRange, key: key, value: try value(depth: depth + 1)))
                        space()
                    } while take(",")
                    guard take("}") else { throw JSONTextError.notJSON }
                }
                return Node(range: start..<at, kind: .object(members))
            }
            if take("[") {
                var elements: [Node] = []
                space()
                if !take("]") {
                    repeat {
                        space()
                        elements.append(try value(depth: depth + 1))
                        space()
                    } while take(",")
                    guard take("]") else { throw JSONTextError.notJSON }
                }
                return Node(range: start..<at, kind: .array(elements))
            }
            if bytes[at] == UInt8(ascii: "\"") {
                let decoded = try string()
                return Node(range: start..<at, kind: .string(decoded))
            }
            for word in ["true", "false", "null"] where bytes[at...].starts(with: word.utf8) {
                at += word.utf8.count
                return Node(range: start..<at, kind: .other)
            }
            while at < bytes.count, "-+.eE0123456789".utf8.contains(bytes[at]) { at += 1 }
            guard at > start, Double(String(decoding: bytes[start..<at], as: UTF8.self)) != nil else { throw JSONTextError.notJSON }
            return Node(range: start..<at, kind: .other)
        }

        /// The string starting at `at`. Nil when it holds half of a surrogate pair, which cannot be written back.
        private mutating func string() throws -> String? {
            guard take("\"") else { throw JSONTextError.notJSON }
            var out: [UInt8] = []
            var broken = false
            while at < bytes.count {
                let byte = bytes[at]
                at += 1
                if byte == UInt8(ascii: "\"") { return broken ? nil : String(decoding: out, as: UTF8.self) }
                guard byte >= 0x20 else { throw JSONTextError.notJSON }
                guard byte == UInt8(ascii: "\\") else { out.append(byte); continue }
                guard at < bytes.count else { break }
                let escape = bytes[at]
                at += 1
                switch escape {
                case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): out.append(escape)
                case UInt8(ascii: "b"): out.append(0x08)
                case UInt8(ascii: "f"): out.append(0x0C)
                case UInt8(ascii: "n"): out.append(0x0A)
                case UInt8(ascii: "r"): out.append(0x0D)
                case UInt8(ascii: "t"): out.append(0x09)
                case UInt8(ascii: "u"):
                    var code = try hex()
                    if (0xD800..<0xDC00).contains(code), at + 1 < bytes.count, bytes[at] == UInt8(ascii: "\\"), bytes[at + 1] == UInt8(ascii: "u") {
                        at += 2
                        let low = try hex()
                        if (0xDC00..<0xE000).contains(low) { code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00) } else { broken = true }
                    }
                    if let scalar = Unicode.Scalar(code) { out += Array(String(Character(scalar)).utf8) } else { broken = true }
                default:
                    throw JSONTextError.notJSON
                }
            }
            throw JSONTextError.notJSON
        }

        private mutating func hex() throws -> UInt32 {
            guard at + 4 <= bytes.count, let code = UInt32(String(decoding: bytes[at..<at + 4], as: UTF8.self), radix: 16) else {
                throw JSONTextError.notJSON
            }
            at += 4
            return code
        }
    }
}
