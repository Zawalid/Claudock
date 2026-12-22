import Foundation

/// One item of a CLI config folder that can be shared with the main folder or kept fresh.
///
/// `settings.json` and `.claude.json` are deliberately not items: each account keeps its own.
public enum ShareItem: Hashable, Sendable {
    case projects
    case claudeMD
    case agents
    /// One entry under `skills/`, by its name.
    case skill(String)

    /// The path of the item inside a CLI folder, such as `skills/alpha`.
    public var relativePath: String {
        switch self {
        case .projects: "projects"
        case .claudeMD: "CLAUDE.md"
        case .agents: "agents"
        case .skill(let name): "skills/\(name)"
        }
    }
}

public enum ShareState: Equatable, Sendable {
    /// A symlink that resolves to the same item in the main folder.
    case shared
    /// A real file or folder owned by the copy.
    case fresh
    /// Nothing there.
    case absent
    /// A dangling symlink, or a symlink pointing anywhere other than the main item.
    case broken
}

public enum ShareError: Error, Equatable, LocalizedError {
    case copyRunning
    case confirmationRequired(Int64)
    case cancelled
    case invalidTarget(ShareState)
    case invalidItem(String)
    case noCLIFolder
    case sameFolder
    case stalePlan
    case skillsFolderLinked
    case sourceMissing(String)
    case movedToTrashButLinkFailed(String)
    case notEnoughSpace(needed: Int64, available: Int64)

    public var errorDescription: String? {
        switch self {
        case .copyRunning:
            "Quit this account's copy and its CLI first; nothing was changed."
        case .confirmationRequired(let bytes):
            "This switch moves or copies \(bytes) bytes and needs a confirmation; nothing was changed."
        case .cancelled:
            "The switch was cancelled; nothing was changed."
        case .invalidTarget(let state):
            "Items can only be switched to shared or fresh, not \(state)."
        case .invalidItem(let name):
            "\"\(name)\" is not an item that can be shared."
        case .noCLIFolder:
            "This account has no CLI folder to manage."
        case .sameFolder:
            "This account uses the main CLI folder itself, so there is nothing to switch."
        case .stalePlan:
            "The item changed since the plan was made; plan again."
        case .skillsFolderLinked:
            "The skills folder is one whole-folder link; replace it with a real folder to switch single skills."
        case .sourceMissing(let name):
            "The main folder has no \(name) to share, so nothing was changed."
        case .movedToTrashButLinkFailed(let name):
            "The account's own \(name) was moved to the Trash, but the link could not be created. Restore \(name) from the Trash (or create the link by hand); the main folder was not touched."
        case .notEnoughSpace(let needed, let available):
            "Not enough free space for the copy: \(needed) bytes needed including a safety margin, \(available) available. Nothing was changed."
        }
    }
}

/// Switches that move or copy more than this need an explicit confirmation.
public let largeSwitchBytes: Int64 = 50 * 1024 * 1024

/// What a switch would do. Built by `planSwitch` without touching the disk; consumed by `applySwitch`.
public struct SwitchPlan: Equatable, Sendable {
    public var item: ShareItem
    public var target: ShareState
    /// The state of the item when the plan was made.
    public var from: ShareState
    /// The copy's CLI folder, or empty when the copy has none.
    public var copyFolder: String
    /// The main CLI folder.
    public var mainFolder: String
    /// The relative symlink target that going shared would create, such as `../.claude/projects`.
    public var linkDestination: String?
    /// Size of the copy's own item that would go to the Trash (to shared), or of the item that would be
    /// copied (to fresh). Symlinks inside are not followed.
    public var bytes: Int64
    /// Human-readable steps, in order; empty when there is nothing to do.
    public var steps: [String]
    /// Why the switch cannot run (for example the main folder has nothing to share); nil when it can.
    public var blockedReason: String? = nil
    /// True when some part of the item could not be measured, so `bytes` is a lower bound. An approximate
    /// size always requires confirmation.
    public var sizeIsApproximate: Bool = false
    /// The symlink destination found when planning a switch of a broken link; a different one at apply time
    /// means the item changed.
    public var brokenLinkDestination: String? = nil

    /// Where the item lives in the copy's folder.
    public var linkPath: String { (copyFolder as NSString).appendingPathComponent(item.relativePath) }
    /// Where the item lives in the main folder.
    public var sourcePath: String { (mainFolder as NSString).appendingPathComponent(item.relativePath) }
}

/// The main CLI folder: `main.cliConfigDir`, else `<home>/.claude`.
func mainCLIFolder(of main: AccountCopy, home: URL = Paths.home) -> String {
    if let dir = main.cliConfigDir, !dir.isEmpty { return Paths.expandTilde(dir, home: home) }
    return home.appendingPathComponent(".claude", isDirectory: true).path
}

private let skippedSkillEntries: Set<String> = ["synced", ".DS_Store"]

/// The state of every item of the copy's CLI folder: `projects`, `CLAUDE.md`, `agents`, and one entry per
/// skill (those in the main `skills/` folder, plus the copy's own). Empty when the copy has no CLI folder
/// or uses the main folder itself.
public func shareState(for copy: AccountCopy, main: AccountCopy) -> [ShareItem: ShareState] {
    guard let copyDir = copyFolder(of: copy) else { return [:] }
    let mainDir = mainCLIFolder(of: main)
    if canonicalPath(copyDir) == canonicalPath(mainDir) { return [:] }

    var result: [ShareItem: ShareState] = [:]
    for item in [ShareItem.projects, .claudeMD, .agents] {
        result[item] = state(of: item, copyFolder: copyDir, mainFolder: mainDir)
    }

    var names = Set(listedSkills(in: mainDir + "/skills", requireLiveSource: true))
    names.formUnion(listedSkills(in: copyDir + "/skills", requireLiveSource: false))
    for name in names {
        result[.skill(name)] = state(of: .skill(name), copyFolder: copyDir, mainFolder: mainDir)
    }
    return result
}

/// Describes a switch without changing anything.
///
/// A switch that cannot run (an invalid item name, or sharing something the main folder does not have) comes
/// back with no steps and a `blockedReason`.
public func planSwitch(_ item: ShareItem, to target: ShareState, copy: AccountCopy, main: AccountCopy) -> SwitchPlan {
    let mainDir = mainCLIFolder(of: main)
    guard let copyDir = copyFolder(of: copy) else {
        return SwitchPlan(
            item: item, target: target, from: .absent, copyFolder: "", mainFolder: mainDir,
            linkDestination: nil, bytes: 0, steps: [], blockedReason: ShareError.noCLIFolder.errorDescription
        )
    }
    var plan = SwitchPlan(
        item: item, target: target, from: .absent, copyFolder: copyDir, mainFolder: mainDir,
        linkDestination: nil, bytes: 0, steps: []
    )
    guard isValid(item) else {
        plan.blockedReason = ShareError.invalidItem(item.relativePath).errorDescription
        return plan
    }
    let from = state(of: item, copyFolder: copyDir, mainFolder: mainDir)
    plan.from = from
    let name = item.relativePath

    switch target {
    case .shared:
        guard from != .shared else { return plan }
        guard FileManager.default.fileExists(atPath: plan.sourcePath) else {
            plan.blockedReason = ShareError.sourceMissing(name).errorDescription
            return plan
        }
        let destination = relativeLinkDestination(link: plan.linkPath, target: plan.sourcePath)
        plan.linkDestination = destination
        let size = measure(plan)
        plan.bytes = size.bytes
        plan.sizeIsApproximate = size.approximate
        if from == .fresh {
            plan.steps.append("Move the account's own \(name) (\(plan.bytes) bytes) to the Trash")
        } else if from == .broken {
            plan.brokenLinkDestination = try? FileManager.default.destinationOfSymbolicLink(atPath: plan.linkPath)
            plan.steps.append("Remove the broken link \(name)")
        }
        plan.steps.append("Link \(name) to \(destination)")
    case .fresh:
        switch from {
        case .fresh, .absent:
            break
        case .shared, .broken:
            plan.brokenLinkDestination = from == .broken
                ? try? FileManager.default.destinationOfSymbolicLink(atPath: plan.linkPath) : nil
            if FileManager.default.fileExists(atPath: plan.sourcePath) {
                let size = measure(plan)
                plan.bytes = size.bytes
                plan.sizeIsApproximate = size.approximate
                plan.steps.append("Copy \(name) from the main folder (\(plan.bytes) bytes) next to the link")
                plan.steps.append(
                    "Replace the link \(name) with the copy (if the app stops in between, a leftover .copying- item "
                        + "next to it still holds the data on disk)"
                )
            } else {
                plan.steps.append("Remove the link \(name); the main folder has nothing to copy")
            }
        }
    case .absent, .broken:
        break
    }
    return plan
}

/// The size a plan would move or copy, measured now.
private func measure(_ plan: SwitchPlan) -> (bytes: Int64, approximate: Bool) {
    switch plan.target {
    case .shared:
        return plan.from == .fresh ? itemSize(atPath: plan.linkPath) : (0, false)
    case .fresh:
        let copies = plan.from == .shared || plan.from == .broken
        return copies && FileManager.default.fileExists(atPath: plan.sourcePath)
            ? itemSize(atPath: plan.sourcePath) : (0, false)
    default:
        return (0, false)
    }
}

/// Leftover `.<name>.copying-<uuid>` and `.<name>.linking-<uuid>` items that an interrupted switch can leave
/// in the copy's CLI folder or its `skills/` folder. Never deleted here: the UI lists them and offers to
/// clean them up. A leftover `.copying-` item still holds the data of a switch to fresh.
public func staleTempItems(copy: AccountCopy) -> [URL] {
    guard let copyDir = copyFolder(of: copy) else { return [] }
    var found: [URL] = []
    for folder in [copyDir, copyDir + "/skills"] {
        for name in rawEntries(in: folder).sorted() where isTempName(name) {
            found.append(URL(fileURLWithPath: folder).appendingPathComponent(name))
        }
    }
    return found
}

private func isTempName(_ name: String) -> Bool {
    guard name.hasPrefix(".") else { return false }
    for tag in [".copying-", ".linking-"] {
        guard let range = name.range(of: tag, options: .backwards) else { continue }
        let suffix = String(name[range.upperBound...])
        if UUID(uuidString: suffix) != nil, range.lowerBound > name.index(after: name.startIndex) { return true }
    }
    return false
}

/// Runs a plan.
///
/// The main folder must not be written to by a running CLI while a fresh copy is made.
///
/// Refuses (changing nothing) when `running` is true, when the plan's target is not shared or fresh, when
/// the item is not a valid item name, when the item changed since planning, when sharing something the main
/// folder does not have, when the size measured now (not the planned one) is over `largeSwitchBytes` or only
/// approximate and `confirm` is false, and, for a switch to fresh, when the volume has less free space than
/// the copy plus a 1 GiB margin (`availableSpace` reads it; nil skips the check).
///
/// - To shared: a link is first created under a temporary sibling name, then the copy's own item goes to
///   the Trash through `remover`, then the link is renamed into place. A failing `remover` leaves the
///   item as it was. If the rename fails after the Trash move, the link is created directly; if that also
///   fails, `.movedToTrashButLinkFailed` tells the user the item is in the Trash.
/// - To fresh: the shared item is copied into a temporary sibling name (`.<name>.copying-<uuid>`), and only
///   after the copy completes is the link removed and the copy renamed into place. A failure or a
///   cancellation removes the temporary copy and leaves the link untouched. The remove-then-rename pair is
///   two separate system calls: a crash between them leaves no link and the finished copy under the
///   `.copying-` name, which `staleTempItems` reports (the data is still on disk).
///
/// `isCancelled` is checked before every file copied; when it returns true the call throws `.cancelled`.
public func applySwitch(
    _ plan: SwitchPlan,
    running: Bool,
    confirm: Bool,
    remover: (URL) throws -> Void = trashItem,
    availableSpace: (URL) -> Int64? = availableCapacity,
    isCancelled: () -> Bool = { false }
) throws {
    if running { throw ShareError.copyRunning }
    guard plan.target == .shared || plan.target == .fresh else { throw ShareError.invalidTarget(plan.target) }
    guard isValid(plan.item) else { throw ShareError.invalidItem(plan.item.relativePath) }
    guard !plan.copyFolder.isEmpty else { throw ShareError.noCLIFolder }
    if canonicalPath(plan.copyFolder) == canonicalPath(plan.mainFolder) { throw ShareError.sameFolder }

    if case .skill = plan.item, isSymlink(atPath: plan.copyFolder + "/skills") {
        throw ShareError.skillsFolderLinked
    }
    let current = state(of: plan.item, copyFolder: plan.copyFolder, mainFolder: plan.mainFolder)
    guard current == plan.from else { throw ShareError.stalePlan }
    if current == .broken {
        let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: plan.linkPath)
        guard destination == plan.brokenLinkDestination else { throw ShareError.stalePlan }
    }
    if current == plan.target || (plan.target == .fresh && current == .absent) { return }
    if plan.target == .shared, !FileManager.default.fileExists(atPath: plan.sourcePath) {
        throw ShareError.sourceMissing(plan.item.relativePath)
    }

    // Measure again: the item may have grown since the plan was made.
    let size = measure(plan)
    let bytes = max(size.bytes, plan.bytes)
    if !confirm, bytes > largeSwitchBytes || size.approximate || plan.sizeIsApproximate {
        throw ShareError.confirmationRequired(bytes)
    }
    if plan.target == .fresh, bytes > 0 {
        let needed = bytes + freeSpaceMargin
        if let available = availableSpace(URL(fileURLWithPath: plan.copyFolder)), available < needed {
            throw ShareError.notEnoughSpace(needed: needed, available: available)
        }
    }

    switch plan.target {
    case .shared: try switchToShared(plan, remover: remover)
    default: try switchToFresh(plan, isCancelled: isCancelled)
    }
}

/// Free space that must remain after a fresh copy.
private let freeSpaceMargin: Int64 = 1024 * 1024 * 1024

/// The space available for important usage on the volume holding `url`, or nil when it cannot be read.
public func availableCapacity(at url: URL) -> Int64? {
    let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
    return values?.volumeAvailableCapacityForImportantUsage
}

// MARK: - Skill links

/// What `repairSkillLinks` did. `kept` has one note per entry it refused to touch.
public struct SkillLinkRepair: Equatable, Sendable {
    public var linked: Int
    public var pruned: Int
    public var kept: [String]

    public init(linked: Int = 0, pruned: Int = 0, kept: [String] = []) {
        self.linked = linked
        self.pruned = pruned
        self.kept = kept
    }
}

/// Links each entry of the main `skills/` folder into the copy's real `skills/` folder, one relative
/// symlink per entry, and prunes dangling links there that pointed into the main folder.
///
/// Skips `synced`, `.DS_Store` and entries whose source is broken. Never replaces a real item of the copy
/// (an empty folder is replaced, anything else is reported in `kept`). Does nothing, with a note, when the
/// copy's `skills` is a whole-folder link or not a folder. Safe to run again.
public func repairSkillLinks(copy: AccountCopy, main: AccountCopy) -> SkillLinkRepair {
    var result = SkillLinkRepair()
    guard let copyDir = copyFolder(of: copy) else { return result }
    let mainDir = mainCLIFolder(of: main)
    if canonicalPath(copyDir) == canonicalPath(mainDir) { return result }

    let fm = FileManager.default
    let mainSkills = mainDir + "/skills"
    let copySkills = copyDir + "/skills"

    if isSymlink(atPath: copySkills) {
        result.kept.append("skills is a whole-folder link, remove it to link entries one by one")
        return result
    }
    var isDirectory: ObjCBool = false
    if fm.fileExists(atPath: copySkills, isDirectory: &isDirectory), !isDirectory.boolValue {
        result.kept.append("skills is a file, not a folder")
        return result
    }

    var mainIsFolder: ObjCBool = false
    if fm.fileExists(atPath: mainSkills, isDirectory: &mainIsFolder), mainIsFolder.boolValue {
        let entries = listedSkills(in: mainSkills, requireLiveSource: true)
        if !entries.isEmpty {
            do {
                try fm.createDirectory(atPath: copySkills, withIntermediateDirectories: true)
            } catch {
                result.kept.append("could not create skills: \(error.localizedDescription)")
                return result
            }
        }
        for name in entries.sorted() {
            let link = copySkills + "/" + name
            let source = mainSkills + "/" + name
            switch linkState(atPath: link) {
            case .absent:
                break
            case .symlink:
                continue
            case .emptyFolder:
                // rmdir fails on a folder that is not empty, so content added meanwhile is never lost.
                guard rmdir(link) == 0 else {
                    result.kept.append("skills/\(name): could not replace the empty folder")
                    continue
                }
            case .own:
                result.kept.append("skills/\(name) has its own content, switch it to shared to link it")
                continue
            }
            do {
                try fm.createSymbolicLink(
                    atPath: link, withDestinationPath: relativeLinkDestination(link: link, target: source)
                )
                result.linked += 1
            } catch {
                result.kept.append("skills/\(name): could not link: \(error.localizedDescription)")
            }
        }
    }

    // Links left behind by entries deleted from the main folder.
    let canonicalMain = canonicalPath(mainDir)
    for name in rawEntries(in: copySkills).sorted() {
        let link = copySkills + "/" + name
        guard let destination = try? fm.destinationOfSymbolicLink(atPath: link),
              !fm.fileExists(atPath: link)
        else { continue }
        let absolute = destination.hasPrefix("/") ? destination : copySkills + "/" + destination
        let resolved = canonicalPath(absolute)
        if resolved == canonicalMain || resolved.hasPrefix(canonicalMain + "/") {
            if (try? fm.removeItem(atPath: link)) != nil { result.pruned += 1 }
        }
    }
    return result
}

// MARK: - Switch steps

private func switchToShared(_ plan: SwitchPlan, remover: (URL) throws -> Void) throws {
    let fm = FileManager.default
    let link = plan.linkPath
    let destination = plan.linkDestination
        ?? relativeLinkDestination(link: link, target: plan.sourcePath)
    try fm.createDirectory(
        atPath: (link as NSString).deletingLastPathComponent, withIntermediateDirectories: true
    )
    // Build the link under a temporary name first, so the final rename is the only step that can fail
    // after the own item has gone to the Trash.
    let temp = tempSibling(of: link, tag: "linking")
    try fm.createSymbolicLink(atPath: temp, withDestinationPath: destination)
    do {
        switch plan.from {
        case .fresh:
            try remover(URL(fileURLWithPath: link))
        case .broken:
            try fm.removeItem(atPath: link)  // a symlink: removes the link only
        default:
            break
        }
    } catch {
        try? fm.removeItem(atPath: temp)
        throw error
    }
    // The own item is gone now. If the rename fails, try to make the link directly before giving up.
    do {
        try fm.moveItem(atPath: temp, toPath: link)
    } catch {
        do {
            try fm.createSymbolicLink(atPath: link, withDestinationPath: destination)
            try? fm.removeItem(atPath: temp)
        } catch {
            if plan.from == .fresh { throw ShareError.movedToTrashButLinkFailed(plan.item.relativePath) }
            throw error
        }
    }
}

private func switchToFresh(_ plan: SwitchPlan, isCancelled: () -> Bool) throws {
    let fm = FileManager.default
    let link = plan.linkPath
    let oldDestination = try fm.destinationOfSymbolicLink(atPath: link)

    guard fm.fileExists(atPath: plan.sourcePath) else {
        try fm.removeItem(atPath: link)  // a symlink: removes the link only
        return
    }
    let temp = tempSibling(of: link, tag: "copying")
    do {
        try copyTree(from: URL(fileURLWithPath: canonicalPath(plan.sourcePath)), to: URL(fileURLWithPath: temp), isCancelled: isCancelled)
        if isCancelled() { throw ShareError.cancelled }
    } catch {
        try? fm.removeItem(atPath: temp)
        throw error
    }
    do {
        try fm.removeItem(atPath: link)  // a symlink: removes the link only
        do {
            try fm.moveItem(atPath: temp, toPath: link)
        } catch {
            try? fm.createSymbolicLink(atPath: link, withDestinationPath: oldDestination)
            throw error
        }
    } catch {
        try? fm.removeItem(atPath: temp)
        throw error
    }
}

/// Copies a file or folder; symlinks inside are copied as symlinks. Checks `isCancelled` before each entry.
private func copyTree(from source: URL, to destination: URL, isCancelled: () -> Bool) throws {
    if isCancelled() { throw ShareError.cancelled }
    let fm = FileManager.default
    let attributes = try fm.attributesOfItem(atPath: source.path)
    switch attributes[.type] as? FileAttributeType {
    case .typeDirectory:
        try fm.createDirectory(at: destination, withIntermediateDirectories: false)
        for name in try fm.contentsOfDirectory(atPath: source.path).sorted() {
            try copyTree(
                from: source.appendingPathComponent(name), to: destination.appendingPathComponent(name),
                isCancelled: isCancelled
            )
        }
        if let permissions = attributes[.posixPermissions] {
            try fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: destination.path)
        }
    case .typeSymbolicLink:
        try fm.createSymbolicLink(
            atPath: destination.path, withDestinationPath: try fm.destinationOfSymbolicLink(atPath: source.path)
        )
    default:
        try fm.copyItem(at: source, to: destination)
    }
}

// MARK: - Helpers

private func copyFolder(of copy: AccountCopy) -> String? {
    guard let dir = copy.cliConfigDir, !dir.isEmpty else { return nil }
    return Paths.expandTilde(dir)
}

private func isValid(_ item: ShareItem) -> Bool {
    guard case .skill(let name) = item else { return true }
    return !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && !name.contains("\0")
        && !skippedSkillEntries.contains(name)
}

private func state(of item: ShareItem, copyFolder: String, mainFolder: String) -> ShareState {
    let source = mainFolder + "/" + item.relativePath
    let path = copyFolder + "/" + item.relativePath
    if case .skill = item, isSymlink(atPath: copyFolder + "/skills") {
        // A whole-folder link: every entry is as shared as the folder is.
        let folderLink = copyFolder + "/skills"
        guard FileManager.default.fileExists(atPath: folderLink) else { return .broken }
        return canonicalPath(folderLink) == canonicalPath(mainFolder + "/skills") ? .shared : .broken
    }
    return linkState(at: path, expecting: source)
}

private func linkState(at path: String, expecting source: String) -> ShareState {
    let fm = FileManager.default
    guard let attributes = try? fm.attributesOfItem(atPath: path) else { return .absent }
    guard attributes[.type] as? FileAttributeType == .typeSymbolicLink else { return .fresh }
    guard fm.fileExists(atPath: path) else { return .broken }
    return canonicalPath(path) == canonicalPath(source) ? .shared : .broken
}

private enum PathKind { case absent, symlink, emptyFolder, own }

private func linkState(atPath path: String) -> PathKind {
    let fm = FileManager.default
    guard let attributes = try? fm.attributesOfItem(atPath: path) else { return .absent }
    switch attributes[.type] as? FileAttributeType {
    case .typeSymbolicLink:
        return .symlink
    case .typeDirectory:
        return ((try? fm.contentsOfDirectory(atPath: path)) ?? ["?"]).isEmpty ? .emptyFolder : .own
    default:
        return .own
    }
}

private func isSymlink(atPath path: String) -> Bool {
    (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil
}

/// Every entry name in `folder`, including dangling links; empty when it is not a readable folder.
private func rawEntries(in folder: String) -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
}

/// The skill entry names in `folder`, without `synced` and every dot-prefixed entry (`.DS_Store`, leftover
/// temp names). With `requireLiveSource`, a dangling link is left out (it cannot be a source).
private func listedSkills(in folder: String, requireLiveSource: Bool) -> [String] {
    rawEntries(in: folder).filter { name in
        if skippedSkillEntries.contains(name) || name.hasPrefix(".") { return false }
        return !requireLiveSource || FileManager.default.fileExists(atPath: folder + "/" + name)
    }
}

private func tempSibling(of path: String, tag: String) -> String {
    let url = URL(fileURLWithPath: path)
    return url.deletingLastPathComponent()
        .appendingPathComponent(".\(url.lastPathComponent).\(tag)-\(UUID().uuidString)").path
}

/// The recursive size of a file or folder, counting regular files only and not following symlinks.
/// `approximate` is true when something could not be measured, so `bytes` is a lower bound.
private func itemSize(atPath path: String) -> (bytes: Int64, approximate: Bool) {
    let fm = FileManager.default
    let resolved = canonicalPath(path)
    guard let attributes = try? fm.attributesOfItem(atPath: resolved) else { return (0, true) }
    if attributes[.type] as? FileAttributeType != .typeDirectory {
        return ((attributes[.size] as? NSNumber)?.int64Value ?? 0, false)
    }
    var failed = false
    guard let walker = fm.enumerator(
        at: URL(fileURLWithPath: resolved),
        includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
        errorHandler: { _, _ in
            failed = true
            return true
        }
    ) else { return (0, true) }
    var total: Int64 = 0
    for case let url as URL in walker {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]) else {
            failed = true
            continue
        }
        if values.isRegularFile == true { total += Int64(values.fileSize ?? 0) }
    }
    return (total, failed)
}

/// The path of `target` relative to the folder that holds `link`, such as `../../.claude/skills/x`.
/// Both sides are canonical, so the result is right even when a parent folder is itself a symlink.
private func relativeLinkDestination(link: String, target: String) -> String {
    let from = canonicalPath((link as NSString).deletingLastPathComponent)
        .split(separator: "/").map(String.init)
    let targetFolder = canonicalPath((target as NSString).deletingLastPathComponent)
        .split(separator: "/").map(String.init)
    let to = targetFolder + [(target as NSString).lastPathComponent]
    var common = 0
    while common < from.count, common < to.count - 1, from[common] == to[common] { common += 1 }
    let ups = Array(repeating: "..", count: from.count - common)
    return (ups + to[common...]).joined(separator: "/")
}

/// `realpath` of the path, or, when it does not fully exist, of its longest existing prefix plus the rest.
/// A dangling symlink therefore resolves through its parents only.
private func canonicalPath(_ path: String) -> String {
    func real(_ candidate: String) -> String? {
        guard let pointer = realpath(candidate, nil) else { return nil }
        defer { free(pointer) }
        return String(cString: pointer)
    }
    if let resolved = real(path) { return resolved }
    var rest: [String] = []
    var current = URL(fileURLWithPath: path).standardizedFileURL
    while current.path != "/" {
        rest.insert(current.lastPathComponent, at: 0)
        current = current.deletingLastPathComponent()
        if let resolved = real(current.path) {
            return ([resolved == "/" ? "" : resolved] + rest).joined(separator: "/")
        }
    }
    return path
}
