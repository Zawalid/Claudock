import Foundation

/// Which paths become which when a folder is renamed.
public struct PathMapping: Codable, Equatable, Sendable {
    public struct Pair: Codable, Equatable, Sendable {
        public var old: String
        public var new: String

        public init(old: String, new: String) {
            self.old = old
            self.new = new
        }
    }

    /// Tried longest `old` first.
    public var pairs: [Pair]
    public var home: String

    public init(pairs: [Pair], home: String) {
        self.pairs = pairs
        self.home = home
    }

    /// The new form of `value`, or nil when it is not one of the paths. A value matches when it is an old path, or
    /// starts with one followed by `/` or a zero byte, written in full or from `~` (which stays that way). A path
    /// that only appears inside other text does not match.
    public func map(_ value: String) -> String? {
        for pair in pairs.sorted(by: { $0.old.utf8.count > $1.old.utf8.count }) {
            if let rest = Self.rest(of: value, after: pair.old) { return pair.new + rest }
            guard let tilde = fromHome(pair.old), let rest = Self.rest(of: value, after: tilde) else { continue }
            return (fromHome(pair.new) ?? pair.new) + rest
        }
        return nil
    }

    public var reversed: PathMapping {
        PathMapping(pairs: pairs.map { Pair(old: $0.new, new: $0.old) }, home: home)
    }

    private func fromHome(_ path: String) -> String? {
        path.utf8.starts(with: (home + "/").utf8) ? "~" + String(decoding: path.utf8.dropFirst(home.utf8.count), as: UTF8.self) : nil
    }

    /// What follows `prefix` in `value`, when `value` is that folder or something in it. Compared byte by byte.
    private static func rest(of value: String, after prefix: String) -> String? {
        let bytes = value.utf8
        guard bytes.starts(with: prefix.utf8) else { return nil }
        let rest = bytes.dropFirst(prefix.utf8.count)
        guard rest.isEmpty || rest.first == UInt8(ascii: "/") || rest.first == 0 else { return nil }
        return String(decoding: rest, as: UTF8.self)
    }
}
