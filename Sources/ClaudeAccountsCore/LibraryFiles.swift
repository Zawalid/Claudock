import Foundation

// What each account's CLI folder holds: skills, agents and commands, read from the real files, and the few
// writes the library pages make. Reading never changes anything. Every write
//   - stays inside the account's own CLI folder and refuses names that could leave it,
//   - never replaces something that is already there (a create refuses, a save backs the old file up first),
//   - records what it did in a `BackupSession`, so the run can be undone like any other.

// MARK: - Names

/// True when `name` can be one entry of a library folder: no folders, no hidden or temporary entries.
public func isValidLibraryName(_ name: String) -> Bool {
    guard !name.isEmpty, name.count <= 100, !name.hasPrefix("."), name != "synced" else { return false }
    guard !name.contains("/"), !name.contains("\\"), !name.contains("\0"), !name.contains(":") else { return false }
    return name.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) && $0 != "\u{7f}" }
}

// MARK: - Front matter

/// The `---` block at the top of a skill, agent or command file, and the text after it.
public struct FrontMatter: Equatable, Sendable {
    public var fields: [String: String]
    public var body: String

    /// A field without surrounding quotes, or nil.
    public subscript(_ key: String) -> String? { fields[key] }
}

/// Reads the block of `key: value` lines between two `---` lines at the top of `text`. Folded (`>`) and literal
/// (`|`) values and indented continuation lines are joined with spaces. Without a block the fields are empty and
/// the body is the whole text.
public func parseFrontMatter(_ text: String) -> FrontMatter {
    var source = text
    if source.hasPrefix("\u{FEFF}") { source.removeFirst() }
    let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else {
        return FrontMatter(fields: [:], body: source)
    }
    guard let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else {
        return FrontMatter(fields: [:], body: source)
    }
    var fields: [String: String] = [:]
    var key: String?
    var parts: [String] = []
    func flush() {
        if let key { fields[key] = unquoted(parts.joined(separator: " ").trimmingCharacters(in: .whitespaces)) }
        key = nil
        parts = []
    }
    for line in lines[1..<end] {
        let indented = line.first == " " || line.first == "\t"
        if indented, key != nil {
            parts.append(line.trimmingCharacters(in: .whitespaces))
            continue
        }
        if let colon = line.firstIndex(of: ":"), !indented {
            flush()
            let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            var value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if value == ">" || value == "|" || value == ">-" || value == "|-" { value = "" }
            if !name.isEmpty {
                key = name
                parts = value.isEmpty ? [] : [value]
            }
        }
    }
    flush()
    let body = lines[(end + 1)...].joined(separator: "\n")
    return FrontMatter(fields: fields, body: body.hasPrefix("\n") ? String(body.dropFirst()) : body)
}

private func unquoted(_ value: String) -> String {
    guard value.count >= 2, let first = value.first, let last = value.last, first == last, first == "\"" || first == "'" else {
        return value
    }
    let inner = String(value.dropFirst().dropLast())
    guard first == "\"" else { return inner }
    var out = ""
    var escaped = false
    for character in inner {
        if escaped {
            out.append(character)
            escaped = false
        } else if character == "\\" {
            escaped = true
        } else {
            out.append(character)
        }
    }
    if escaped { out.append("\\") }
    return out
}

/// A value as one safe `key: value` line: quoted when plain text would be read differently.
public func frontMatterValue(_ value: String) -> String {
    let flat = value.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ")
        .trimmingCharacters(in: .whitespaces)
    let special = "[]{}>|*&!%@`'\"#-?:,"
    let needsQuotes = flat.isEmpty || flat.contains(": ") || flat.contains(" #") || flat.hasSuffix(":")
        || (flat.first.map { special.contains($0) } ?? false)
    guard needsQuotes else { return flat }
    let escaped = flat.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    return "\"" + escaped + "\""
}

/// Changes the front matter of `text` and keeps everything else as it was. A key in `set` with a value replaces that
/// field (a folded or continued value included), with `nil` removes it, and one that is not there yet is added at
/// the end of the block. Fields not named stay untouched. `body`, when given, replaces the text after the block.
public func rewriteFrontMatter(in text: String, set changes: [(key: String, value: String?)], body: String? = nil) -> String {
    var source = text
    if source.hasPrefix("\u{FEFF}") { source.removeFirst() }
    let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    var header: [String] = []
    var rest: [String] = lines
    if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
       let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
        header = Array(lines[1..<end])
        rest = Array(lines[(end + 1)...])
    }
    // Group the block into entries: a top-level `key:` line and the indented lines that continue it.
    var entries: [(key: String?, lines: [String])] = []
    for line in header {
        let indented = line.first == " " || line.first == "\t"
        if !indented, let colon = line.firstIndex(of: ":") {
            entries.append((String(line[..<colon]).trimmingCharacters(in: .whitespaces), [line]))
        } else if !entries.isEmpty {
            entries[entries.count - 1].lines.append(line)
        } else {
            entries.append((nil, [line]))
        }
    }
    for change in changes {
        if let index = entries.firstIndex(where: { $0.key == change.key }) {
            if let value = change.value { entries[index].lines = ["\(change.key): \(frontMatterValue(value))"] } else { entries.remove(at: index) }
        } else if let value = change.value {
            entries.append((change.key, ["\(change.key): \(frontMatterValue(value))"]))
        }
    }
    var out = ["---"] + entries.flatMap(\.lines) + ["---"]
    if let body {
        out += [""] + body.components(separatedBy: "\n")
    } else {
        out += rest
    }
    return out.joined(separator: "\n")
}

// MARK: - What is there

/// One skill folder of an account.
public struct LibrarySkillFile: Equatable, Sendable {
    public var name: String
    public var description: String
    /// The text of SKILL.md, cut at 64 KB.
    public var text: String
    public var modified: Date?
    /// When the folder appeared.
    public var added: Date? = nil
    /// The folder, `<cli>/skills/<name>`.
    public var path: String
    /// A link to somewhere else rather than a folder of its own.
    public var isLink: Bool
    /// The link leads nowhere.
    public var isBroken: Bool
    /// The page it was added from, when it was added from one.
    public var addedFrom: String? = nil
}

extension LibrarySkillFile {
    fileprivate func added(at date: Date?) -> LibrarySkillFile {
        var copy = self
        copy.added = date
        return copy
    }
}

/// One agent file of an account.
public struct LibraryAgentFile: Equatable, Sendable {
    /// The file name without `.md`.
    public var name: String
    public var description: String
    public var model: String
    /// The tools as written, or empty for all of them.
    public var tools: String
    /// The text after the front matter.
    public var prompt: String
    public var modified: Date?
    public var path: String
}

/// One command file of an account.
public struct LibraryCommandFile: Equatable, Sendable {
    public var name: String
    public var description: String
    public var model: String
    /// The `allowed-tools` field as written, or empty for no limit.
    public var tools: String
    /// The text after the front matter.
    public var prompt: String
    public var modified: Date?
    public var path: String
}

/// How a whole library folder (`agents`, `commands`) relates to the main one.
public enum LibraryFolderState: Equatable, Sendable {
    case absent
    /// A real folder of this account's own.
    case own
    /// A link to the main account's folder.
    case sharedWithMain
    /// A link to somewhere else, or one that leads nowhere.
    case other
}

/// Everything one account's CLI folder holds.
public struct AccountLibrary: Equatable, Sendable {
    /// The CLI folder, or nil when the account has none.
    public var cliFolder: String?
    public var skills: [LibrarySkillFile] = []
    public var agents: [LibraryAgentFile] = []
    public var commands: [LibraryCommandFile] = []
    public var agentsFolder: LibraryFolderState = .absent
    public var commandsFolder: LibraryFolderState = .absent
    /// `skills` is one link to another folder rather than a folder of entries.
    public var skillsFolderIsLink = false
    /// What each skill is to the main account's folder, from the share engine. Empty for the main account.
    public var skillStates: [String: ShareState] = [:]

    public init(cliFolder: String? = nil) { self.cliFolder = cliFolder }
}

/// Reads an account's library. `copy` and `main` must have their CLI folders set (the default account's is
/// `<home>/.claude` when empty).
public func readLibrary(for copy: AccountCopy, main: AccountCopy, home: URL = Paths.home) -> AccountLibrary {
    let folder: String
    if let dir = copy.cliConfigDir, !dir.isEmpty {
        folder = Paths.expandTilde(dir, home: home)
    } else if copy.isDefault {
        folder = home.appendingPathComponent(".claude", isDirectory: true).path
    } else {
        return AccountLibrary(cliFolder: nil)
    }
    var library = AccountLibrary(cliFolder: folder)
    var mainCopy = main
    if (mainCopy.cliConfigDir ?? "").isEmpty { mainCopy.cliConfigDir = mainCLIFolder(of: main, home: home) }
    var account = copy
    account.cliConfigDir = folder

    library.skillsFolderIsLink = isLink(folder + "/skills")
    library.skills = readSkills(in: folder + "/skills")
    library.agents = readAgents(in: folder + "/agents")
    library.commands = readCommands(in: folder + "/commands")
    let mainFolder = mainCLIFolder(of: mainCopy, home: home)
    library.agentsFolder = folderState(folder + "/agents", mainFolder: mainFolder + "/agents")
    library.commandsFolder = folderState(folder + "/commands", mainFolder: mainFolder + "/commands")
    if !copy.isDefault {
        for (item, state) in shareState(for: account, main: mainCopy) {
            if case .skill(let name) = item { library.skillStates[name] = state }
        }
    }
    return library
}

private func isLink(_ path: String) -> Bool {
    (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil
}

private func entries(in folder: String) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])
        .filter { !$0.hasPrefix(".") && $0 != "synced" }
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
}

private func modified(_ path: String) -> Date? {
    (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
}

private func text(at path: String) -> String? {
    guard let data = FileManager.default.contents(atPath: path) else { return nil }
    return String(decoding: data, as: UTF8.self)
}

private func folderState(_ path: String, mainFolder: String) -> LibraryFolderState {
    let fm = FileManager.default
    guard (try? fm.attributesOfItem(atPath: path)) != nil else { return .absent }
    guard isLink(path) else { return .own }
    guard fm.fileExists(atPath: path) else { return .other }
    let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    let main = URL(fileURLWithPath: mainFolder).resolvingSymlinksInPath().path
    return resolved == main ? .sharedWithMain : .other
}

private func readSkills(in folder: String) -> [LibrarySkillFile] {
    let fm = FileManager.default
    return entries(in: folder).compactMap { name in
        let path = folder + "/" + name
        let link = isLink(path)
        var isDirectory: ObjCBool = false
        let exists = fm.fileExists(atPath: path, isDirectory: &isDirectory)
        if link, !exists { return LibrarySkillFile(name: name, description: "", text: "", modified: nil, path: path, isLink: true, isBroken: true) }
        guard exists, isDirectory.boolValue else { return nil }
        let file = ["SKILL.md", "skill.md"].map { path + "/" + $0 }.first { fm.fileExists(atPath: $0) }
        let content = file.flatMap { text(at: $0) } ?? ""
        let description = parseFrontMatter(content)["description"] ?? ""
        return LibrarySkillFile(
            name: name, description: description, text: String(content.prefix(65_536)), modified: file.flatMap(modified) ?? modified(path),
            path: path, isLink: link, isBroken: false, addedFrom: skillSource(at: path)
        ).added(at: (try? fm.attributesOfItem(atPath: path))?[.creationDate] as? Date)
    }
}

private func readAgents(in folder: String) -> [LibraryAgentFile] {
    entries(in: folder).compactMap { file in
        guard file.hasSuffix(".md"), file.count > 3 else { return nil }
        let path = folder + "/" + file
        guard let content = text(at: path) else { return nil }
        let parsed = parseFrontMatter(content)
        let name = String(file.dropLast(3))
        return LibraryAgentFile(
            name: name, description: parsed["description"] ?? "", model: parsed["model"] ?? "",
            tools: parsed["tools"] ?? "", prompt: parsed.body, modified: modified(path), path: path
        )
    }
}

private func readCommands(in folder: String) -> [LibraryCommandFile] {
    entries(in: folder).compactMap { file in
        guard file.hasSuffix(".md"), file.count > 3 else { return nil }
        let path = folder + "/" + file
        guard let content = text(at: path) else { return nil }
        let parsed = parseFrontMatter(content)
        return LibraryCommandFile(
            name: String(file.dropLast(3)), description: parsed["description"] ?? "", model: parsed["model"] ?? "",
            tools: parsed["allowed-tools"] ?? "", prompt: parsed.body, modified: modified(path), path: path
        )
    }
}

// MARK: - Writes

public enum LibraryError: Error, Equatable, LocalizedError {
    case noCLIFolder
    case invalidName(String)
    case alreadyThere(String)
    case missing(String)
    case notAFile(String)
    case folderIsLinked(String)
    case notASkill(String)
    case readsMains(String)

    public var errorDescription: String? {
        switch self {
        case .noCLIFolder: "This account has no CLI folder."
        case .invalidName(let name): "\"\(name)\" cannot be used as a name. Use letters, numbers, dashes and underscores."
        case .alreadyThere(let name): "\(name) is already there, so nothing was changed."
        case .missing(let name): "\(name) is not there any more, so nothing was changed."
        case .notAFile(let path): "\(path) is not a file, so nothing was changed."
        case .readsMains(let name): "This account reads Main's \(name) through a link, so writing it would change Main's file. Give this account its own copy first."
        case .notASkill(let path): "\(path) is not a skill folder: it has no SKILL.md, so nothing was copied."
        case .folderIsLinked(let name): "\(name) is a link to another folder. Give this account its own \(name) first, so only this account changes."
        }
    }
}

/// What a library write made, for the toast and Activity.
public struct LibraryWriteResult: Equatable, Sendable {
    public var changed: [String]
}

/// The starting text of a new skill.
public func newSkillText(name: String, description: String) -> String {
    let line = description.trimmingCharacters(in: .whitespacesAndNewlines)
        .replacingOccurrences(of: "\n", with: " ")
    return """
    ---
    name: \(name)
    description: \(line.isEmpty ? "Describe when Claude should use this skill." : line)
    ---

    # \(name)

    Write the steps Claude should follow here.

    """
}

/// The starting text of a new agent.
public func newAgentText(name: String, description: String, model: String, tools: String) -> String {
    let line = description.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
    var header = ["---", "name: \(name)", "description: \(line.isEmpty ? "Describe when Claude should use this agent." : line)"]
    if !tools.isEmpty { header.append("tools: \(tools)") }
    if !model.isEmpty, model.lowercased() != "inherit" { header.append("model: \(model.lowercased())") }
    header.append("---")
    return header.joined(separator: "\n") + "\n\nYou are \(name). Write what this agent should do here.\n"
}

/// The starting text of a new command.
public func newCommandText(name: String, description: String) -> String {
    let line = description.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
    return "---\ndescription: \(line.isEmpty ? "Describe what this command does." : line)\n---\n\nWrite what Claude should do when you type /\(name).\n"
}

func library(_ copy: AccountCopy, home: URL) throws -> String {
    guard let dir = copy.cliConfigDir, !dir.isEmpty else {
        if copy.isDefault { return home.appendingPathComponent(".claude", isDirectory: true).path }
        throw LibraryError.noCLIFolder
    }
    return Paths.expandTilde(dir, home: home)
}

/// Makes `skills/<name>/SKILL.md`. Refuses a name that is taken.
@discardableResult
public func createSkill(
    name: String, text: String, in copy: AccountCopy, backup: BackupSession, home: URL = Paths.home
) throws -> LibraryWriteResult {
    guard isValidLibraryName(name) else { throw LibraryError.invalidName(name) }
    let root = try library(copy, home: home)
    if isLink(root + "/skills") { throw LibraryError.folderIsLinked("skills") }
    let folder = URL(fileURLWithPath: root + "/skills/" + name, isDirectory: true)
    guard (try? FileManager.default.attributesOfItem(atPath: folder.path)) == nil else { throw LibraryError.alreadyThere(name) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    backup.recordAdded(folder)
    do {
        try Data(text.utf8).write(to: folder.appendingPathComponent("SKILL.md"), options: .atomic)
    } catch {
        try? FileManager.default.removeItem(at: folder)
        throw error
    }
    return LibraryWriteResult(changed: [folder.path])
}

/// Makes `agents/<name>.md` or `commands/<name>.md`. Refuses a name that is taken.
@discardableResult
public func createMarkdownEntry(
    folder kind: String, name: String, text: String, in copy: AccountCopy, backup: BackupSession, home: URL = Paths.home
) throws -> LibraryWriteResult {
    precondition(kind == "agents" || kind == "commands")
    guard isValidLibraryName(name) else { throw LibraryError.invalidName(name) }
    let root = try library(copy, home: home)
    if isLink(root + "/" + kind) { throw LibraryError.folderIsLinked(kind) }
    let file = URL(fileURLWithPath: root + "/\(kind)/" + name + ".md")
    guard (try? FileManager.default.attributesOfItem(atPath: file.path)) == nil else { throw LibraryError.alreadyThere(name) }
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: file, options: .atomic)
    backup.recordAdded(file)
    return LibraryWriteResult(changed: [file.path])
}

/// Replaces the text of an existing agent or command file. The old file is copied into the backup first.
@discardableResult
public func saveMarkdownEntry(at path: String, text: String, backup: BackupSession) throws -> LibraryWriteResult {
    let url = URL(fileURLWithPath: path)
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { throw LibraryError.missing(url.lastPathComponent) }
    guard !isDirectory.boolValue else { throw LibraryError.notAFile(path) }
    // A file reached through a linked folder is Main's file: saving it would change every account that reads it.
    try backup.backupAndRecordRefresh(url)
    try Data(text.utf8).write(to: url, options: .atomic)
    return LibraryWriteResult(changed: [path])
}

/// Gives `copy` its own copy of a skill that lives in `source`'s folder, without touching the source.
/// Refuses when the copy already has an entry of that name.
@discardableResult
public func copySkill(
    named name: String, from source: AccountCopy, to copy: AccountCopy, backup: BackupSession, home: URL = Paths.home
) throws -> LibraryWriteResult {
    guard isValidLibraryName(name) else { throw LibraryError.invalidName(name) }
    let from = try library(source, home: home) + "/skills/" + name
    let toRoot = try library(copy, home: home)
    if isLink(toRoot + "/skills") { throw LibraryError.folderIsLinked("skills") }
    let to = toRoot + "/skills/" + name
    guard FileManager.default.fileExists(atPath: from) else { throw LibraryError.missing(name) }
    guard (try? FileManager.default.attributesOfItem(atPath: to)) == nil else { throw LibraryError.alreadyThere(name) }
    try FileManager.default.createDirectory(atPath: toRoot + "/skills", withIntermediateDirectories: true)
    let resolved = URL(fileURLWithPath: from).resolvingSymlinksInPath()
    try FileManager.default.copyItem(at: resolved, to: URL(fileURLWithPath: to))
    backup.recordAdded(URL(fileURLWithPath: to))
    return LibraryWriteResult(changed: [to])
}

/// Moves one entry of a library folder (a skill folder, a link, an agent or command file) to the Trash.
/// A link goes to the Trash as the link only; what it points at is not touched.
@discardableResult
public func trashLibraryEntry(
    kind: String, name: String, in copy: AccountCopy, remover: (URL) throws -> Void = trashItem, home: URL = Paths.home
) throws -> LibraryWriteResult {
    precondition(kind == "skills" || kind == "agents" || kind == "commands")
    guard isValidLibraryName(name) else { throw LibraryError.invalidName(name) }
    let root = try library(copy, home: home)
    if isLink(root + "/" + kind) { throw LibraryError.folderIsLinked(kind) }
    let path = root + "/" + kind + "/" + (kind == "skills" ? name : name + ".md")
    guard (try? FileManager.default.attributesOfItem(atPath: path)) != nil else { throw LibraryError.missing(name) }
    try remover(URL(fileURLWithPath: path))
    return LibraryWriteResult(changed: [path])
}

/// Copies a skill folder from anywhere on this Mac into `copy`'s skills as `name`. The folder must hold a SKILL.md.
/// Refuses a name that is taken; the source is never changed.
@discardableResult
public func importSkillFolder(
    from source: URL, as name: String, into copy: AccountCopy, backup: BackupSession, home: URL = Paths.home
) throws -> LibraryWriteResult {
    guard isValidLibraryName(name) else { throw LibraryError.invalidName(name) }
    let fm = FileManager.default
    let resolved = source.resolvingSymlinksInPath()
    var isDirectory: ObjCBool = false
    guard fm.fileExists(atPath: resolved.path, isDirectory: &isDirectory), isDirectory.boolValue,
          ["SKILL.md", "skill.md"].contains(where: { fm.fileExists(atPath: resolved.appendingPathComponent($0).path) })
    else { throw LibraryError.notASkill(source.path) }
    let root = try library(copy, home: home)
    if isLink(root + "/skills") { throw LibraryError.folderIsLinked("skills") }
    let to = URL(fileURLWithPath: root + "/skills/" + name, isDirectory: true)
    guard (try? fm.attributesOfItem(atPath: to.path)) == nil else { throw LibraryError.alreadyThere(name) }
    try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.copyItem(at: resolved, to: to)
    backup.recordAdded(to)
    return LibraryWriteResult(changed: [to.path])
}
