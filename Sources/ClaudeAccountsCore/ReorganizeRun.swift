import Foundation

// Performing a reorganization, with the steps a rename takes, so that the same walk back undoes it.

extension RenameRun {
    /// Every conversation folder is put aside first and then given its new name, so that one can take a name
    /// another gave up. Returns the memory notes kept under another name.
    mutating func performBatch(_ plan: RenamePlan) throws -> [String] {
        let fm = FileManager.default
        let mark = ".reorganizing-" + String(UUID().uuidString.prefix(8))
        var waiting: [(aside: String, move: FolderMove)] = []
        for move in plan.moves {
            let aside = move.from + mark
            if let only = move.only {
                for name in only {
                    try fm.createDirectory(atPath: ((aside + "/" + name) as NSString).deletingLastPathComponent,
                                           withIntermediateDirectories: true)
                    try self.move(move.from + "/" + name, to: aside + "/" + name)
                }
            } else {
                try self.move(move.from, to: aside)
            }
            if fm.fileExists(atPath: aside) { waiting.append((aside, move)) }
        }
        var kept: [String] = []
        let oldNames = Dictionary(plan.batch.map { (encodedFolderName($0.old), ($0.old as NSString).lastPathComponent) },
                                  uniquingKeysWith: { first, _ in first })
        for (aside, move) in waiting {
            if fm.fileExists(atPath: move.to) {
                let name = (move.from as NSString).lastPathComponent
                kept += try merge(FolderMove(from: aside, to: move.to, merges: true), oldName: oldNames[name] ?? name)
            } else {
                try self.move(aside, to: move.to)
            }
        }
        // What the new place already had stays, under the old name once every name is settled, and is said.
        for (aside, move) in waiting where fm.fileExists(atPath: aside) {
            var at = aside
            if !fm.fileExists(atPath: move.from) {
                try self.move(aside, to: move.from)
                at = move.from
            }
            stayed += ((try? fm.contentsOfDirectory(atPath: at)) ?? []).sorted().map { at + "/" + $0 }
        }
        // Where each conversation folder is now, to reach what was in it.
        let stores = PathMapping(pairs: plan.moves.map { .init(old: $0.from, new: $0.to) }, home: mapping.home)
        for transcript in plan.transcripts {
            let now = stores.map(transcript) ?? transcript
            if fm.fileExists(atPath: now) { try relocate(now) }
        }
        for file in plan.files {
            let now = stores.map(file) ?? file
            if fm.fileExists(atPath: now) { try rewrite(now, collisions: .keepExisting) }
        }
        for history in plan.histories { try rewriteLines(history, skipping: plan.strangers) }
        return kept
    }
}

/// Folders put aside that are still there.
func leftAside(_ plan: RenamePlan) -> [String] {
    var out: [String] = []
    for store in Set(plan.moves.map { ($0.from as NSString).deletingLastPathComponent }) {
        out += ((try? FileManager.default.contentsOfDirectory(atPath: store)) ?? [])
            .filter { $0.contains(".reorganizing-") }.map { store + "/" + $0 }
    }
    return out.sorted()
}
