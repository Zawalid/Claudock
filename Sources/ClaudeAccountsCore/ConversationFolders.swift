import Foundation

// Claude Code keeps a project's conversations and memory in `<config>/projects/<name>`, where the name is the
// folder's path with everything but letters and digits turned into dashes. The name cannot be read back, so what
// belongs to a folder is decided by the paths recorded in the transcripts inside.

/// Why a project cannot be renamed. Each says what to do about it.
public enum RenameRefusal: Error, Equatable, LocalizedError {
    case badName
    case nameTaken
    case unsupportedCharacters
    case tooLong
    case protectedFolder(String)
    case link(String)
    case missing(String)
    case stillThere(String)
    case conversationNotFound(String)
    case sharedFolder(String)
    case historyExists(String)
    case unreadable(String)
    case alreadyUndone
    case unfinished
    case renamedSince(String)

    public var errorDescription: String? {
        switch self {
        case .badName:
            "That is not a folder name. Use a name without / or :, other than . and .."
        case .nameTaken:
            "Something there already has that name. Choose another."
        case .unsupportedCharacters:
            "Use plain English letters, digits and punctuation. How Claude names folders with other characters has not been checked."
        case .tooLong:
            "That path is too long for Claude to keep its conversations under. Choose a shorter name."
        case .protectedFolder(let path):
            "\(path) is, or holds, a folder Claude or this app needs. It cannot be renamed here."
        case .link(let path):
            "\(path) is a link to another folder. Rename the folder it points to."
        case .missing(let path):
            "\(path) is not there."
        case .stillThere(let path):
            "\(path) is still there. Rename it instead."
        case .conversationNotFound(let title):
            "The conversation \(title) is not where this app expects it, so renaming could leave it behind. Nothing was changed."
        case .historyExists(let path):
            "Claude already has conversations or memory under \(path), from an earlier folder. Choose another name."
        case .unreadable(let path):
            "\(path) cannot be read, so it cannot be changed safely. Check the file, then try again."
        case .alreadyUndone:
            "That rename has already been undone."
        case .unfinished:
            "That rename was interrupted. Put it back instead."
        case .renamedSince(let path):
            "\(path) has been renamed again since. Undo the later rename first."
        case .sharedFolder(let other):
            "Claude keeps this project's conversations in the same folder as those of \(other), because the two names look alike to it. Renaming would take both."
        }
    }
}

public func encodedFolderName(_ path: String) -> String {
    String(decoding: path.utf16.map { unit -> UInt8 in
        switch unit {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: UInt8(unit)
        default: UInt8(ascii: "-")
        }
    }, as: UTF8.self)
}

/// The folder a transcript belongs to: the one Claude last said it moved to, else the first one it ran in.
public func recordedFolder(of transcript: URL) -> String? {
    guard let data = try? Data(contentsOf: transcript, options: .mappedIfSafe) else { return nil }
    return lastRelocation(in: data) ?? firstFolder(in: data)
}

/// The folder named by the last `relocated` line of `data`, if it has one.
func lastRelocation(in data: Data) -> String? {
    var end = data.endIndex
    while let hit = data.range(of: Data(#""relocated""#.utf8), options: .backwards, in: data.startIndex..<end) {
        let start = data[data.startIndex..<hit.lowerBound].lastIndex(of: 0x0A).map { $0 + 1 } ?? data.startIndex
        let stop = data[hit.upperBound...].firstIndex(of: 0x0A) ?? data.endIndex
        if let object = parseLine(Data(data[start..<stop])), object["type"] as? String == "relocated",
           let folder = object["relocatedCwd"] as? String, !folder.isEmpty {
            return folder
        }
        end = start
    }
    return nil
}

private func firstFolder(in data: Data) -> String? {
    var start = data.startIndex
    while start < data.endIndex {
        let stop = data[start...].firstIndex(of: 0x0A) ?? data.endIndex
        let found = autoreleasepool { () -> String? in
            guard stop - start <= TranscriptReading.keep, let object = parseLine(Data(data[start..<stop])) else { return nil }
            return (object["cwd"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        }
        if let found { return found }
        start = stop < data.endIndex ? stop + 1 : data.endIndex
    }
    return nil
}

/// One folder of `projects` that belongs to a project.
public struct ConversationFolder: Equatable, Sendable {
    public var url: URL
    /// The folder its conversations ran in.
    public var folder: String
    public var transcripts: [URL]
}

/// The folders of `projects` that belong to `project` and what is inside it. `projects` may be a link.
public func conversationFolders(for project: String, in projects: URL) throws -> [ConversationFolder] {
    let fm = FileManager.default
    let base = URL(fileURLWithPath: realPath(projects.path), isDirectory: true)
    let exact = encodedFolderName(project)
    let names = ((try? fm.contentsOfDirectory(atPath: base.path)) ?? []).filter { $0 == exact || $0.hasPrefix(exact + "-") }
    var out: [ConversationFolder] = []
    for name in names.sorted() {
        let url = base.appendingPathComponent(name, isDirectory: true)
        guard let files = try? fm.contentsOfDirectory(atPath: url.path) else { continue }
        let transcripts = files.filter { $0.hasSuffix(".jsonl") }.sorted().map { url.appendingPathComponent($0) }
        let recorded = transcripts.compactMap(recordedFolder(of:))
        let inside = recorded.filter { isFolder($0, orInside: project) }
        let outside = recorded.filter { !isFolder($0, orInside: project) }
        if let other = outside.first {
            if !inside.isEmpty { throw RenameRefusal.sharedFolder(other) }
            continue
        }
        // With nothing recorded, only the project's own name says whose it is.
        if inside.isEmpty, name != exact { continue }
        out.append(ConversationFolder(url: url, folder: name == exact ? project : inside[0], transcripts: transcripts))
    }
    return out
}

func isFolder(_ path: String, orInside folder: String) -> Bool {
    path == folder || path.hasPrefix(folder + "/")
}

/// The highest folder at or above `path` that is gone: what was renamed, when a session's folder is not there.
/// Nil when `path` exists, or when what is gone is Claude's own (a worktree it removed, not a rename).
public func missingFolder(above path: String, exists: (String) -> Bool) -> String? {
    var walked = ""
    for part in path.split(separator: "/") {
        walked += "/" + part
        if !exists(walked) {
            return walked.split(separator: "/").contains(".claude") ? nil : walked
        }
    }
    return nil
}
