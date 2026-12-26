import Darwin
import Foundation

// Reconnecting a folder that already has history of its own: what comes from the old name is added to what is
// there, and nothing is replaced.

extension RenameRun {
    /// Moves what is in `move.from` into `move.to`. Returns the memory notes kept under another name.
    mutating func merge(_ move: FolderMove, oldName: String) throws -> [String] {
        let fm = FileManager.default
        for name in try fm.contentsOfDirectory(atPath: move.from).sorted() where name != "memory" {
            let source = move.from + "/" + name
            let target = move.to + "/" + name
            var isDirectory: ObjCBool = false
            fm.fileExists(atPath: source, isDirectory: &isDirectory)
            if !fm.fileExists(atPath: target) {
                try self.move(source, to: target)
            } else if !isDirectory.boolValue, !name.hasSuffix(".jsonl") {
                // Claude's own index of the folder: the one already there stays.
                try setAside(source)
            }
            // A conversation under a name already taken stays where it is, and is reported.
        }
        let kept = try mergeMemory(move.from + "/memory", into: move.to + "/memory", oldName: oldName)
        removeEmptyFolders(under: move.from)
        return kept
    }

    private mutating func mergeMemory(_ incoming: String, into memory: String, oldName: String) throws -> [String] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: incoming) else { return [] }
        if !fm.fileExists(atPath: memory) {
            try move(incoming, to: memory)
            return []
        }
        var renamed: [(old: String, new: String)] = []
        for name in try fm.subpathsOfDirectory(atPath: incoming).sorted() where name != "MEMORY.md" {
            let source = incoming + "/" + name
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: source, isDirectory: &isDirectory), !isDirectory.boolValue else { continue }
            let target = memory + "/" + name
            if !fm.fileExists(atPath: target) {
                try fm.createDirectory(atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                try move(source, to: target)
            } else if fm.contentsEqual(atPath: source, andPath: target) {
                try setAside(source)
            } else {
                let new = freeName(name, from: oldName, in: memory)
                try move(source, to: memory + "/" + new)
                renamed.append((name, new))
            }
        }

        let index = incoming + "/MEMORY.md"
        guard fm.fileExists(atPath: index) else { return renamed.map(\.new) }
        let keptIndex = memory + "/MEMORY.md"
        if !fm.fileExists(atPath: keptIndex) { _ = fm.createFile(atPath: keptIndex, contents: Data()) }
        var seen = Set(try lines(of: keptIndex))
        var added: [String] = []
        for var line in try lines(of: index) {
            for note in renamed { line = line.replacingOccurrences(of: "](\(note.old))", with: "](\(note.new))") }
            if !line.trimmingCharacters(in: .whitespaces).isEmpty, seen.insert(line).inserted { added.append(line) }
        }
        if !added.isEmpty { try append(added.joined(separator: "\n") + "\n", to: keptIndex) }
        try setAside(index)
        return renamed.map(\.new)
    }

    private func lines(of file: String) throws -> [String] {
        String(decoding: try Data(contentsOf: URL(fileURLWithPath: file)), as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    private func freeName(_ name: String, from oldName: String, in folder: String) -> String {
        let stem = (name as NSString).deletingPathExtension
        let suffix = (name as NSString).pathExtension
        var count = 1
        while true {
            let new = "\(stem)-from-\(oldName)" + (count == 1 ? "" : "-\(count)") + (suffix.isEmpty ? "" : "." + suffix)
            if !FileManager.default.fileExists(atPath: folder + "/" + new) { return new }
            count += 1
        }
    }

    /// Keeps a file that has no place in the merged folder with the run's copies, where undo finds it.
    private mutating func setAside(_ source: String) throws {
        let folder = session.directory.appendingPathComponent("set-aside/\(record.steps.count)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try move(source, to: folder.path + "/" + (source as NSString).lastPathComponent)
    }

    /// `rmdir` only ever removes a folder that holds nothing.
    private func removeEmptyFolders(under folder: String) {
        let inner = ((try? FileManager.default.subpathsOfDirectory(atPath: folder)) ?? []).sorted { $0.count > $1.count }
        for name in inner { rmdir(folder + "/" + name) }
        rmdir(folder)
    }

    // MARK: Settings

    /// Gives the settings entry of `folder` the allowed tools and servers the other entry has and it lacks.
    mutating func union(_ other: String, into folder: String, in file: String) throws {
        let theirs = try JSONText(try JSONText(Data(other.utf8)).rewriting(mapping, collisions: .replaceExisting).data)
        let at = ["projects", folder]
        func current() throws -> JSONText { try JSONText(try Data(contentsOf: URL(fileURLWithPath: file))) }
        guard try current().value(at: at) != nil else { return }
        for key in ["allowedTools", "mcpServers"] {
            guard let whole = theirs.value(at: [key]) else { continue }
            if try current().value(at: at + [key]) == nil {
                try add(whole, key: key, at: at, in: file)
                continue
            }
            for element in theirs.elements(at: [key]) ?? [] where !((try current().elements(at: at + [key])) ?? []).contains(element) {
                try add(element, key: nil, at: at + [key], in: file)
            }
            for member in theirs.members(at: [key]) ?? [] where try current().value(at: at + [key, member.key]) == nil {
                try add(member.raw, key: member.key, at: at + [key], in: file)
            }
        }
    }

    private mutating func add(_ raw: String, key: String?, at path: [String], in file: String) throws {
        try note(.added(file: file, path: path, key: key, raw: raw))
        try rewriteFile(file) { try JSONText($0).adding(raw, key: key, at: path) }
    }
}
