import AppKit
import SwiftUI
import ClaudeAccountsCore

/// Instructions: the CLAUDE.md of each account, an editor, a line by line comparison and the project files.
struct InstructionsPage: View {
    let model: AppModel

    @State private var current: String?
    @State private var compareChoice: [String: String] = [:]
    @State private var openProjects: Set<String> = []
    @State private var focusRequest = 0
    @State private var pageSize = CGSize(width: 1000, height: 740)
    @State private var compared: (input: DiffInput, diff: Diff)?

    private var ctx: LibraryContext { LibraryContext(model: model) }
    private var lib: LibraryStore { model.workspace.library }

    private var accountID: String? {
        let ids = ctx.accounts.map(\.id)
        if let current, ids.contains(current) { return current }
        return ids.first
    }

    private var projects: [WorkProject] { model.workspace.sessions.projects }
    private var withFile: [WorkProject] {
        projects.filter(\.hasInstructions)
            .sorted { projectFile($0).days < projectFile($1).days }
    }

    private var stacked: Bool { pageSize.width < 968 }

    var body: some View {
        let ctx = ctx
        Group {
            if let id = accountID, !ctx.accounts.isEmpty {
                pageContent(id)
            } else {
                Page {
                    PageHead("Instructions", subtitle: "No account yet.")
                    EmptyNote(symbol: "text.alignleft", title: "Instructions come with an account", text: "Each account reads a CLAUDE.md file at the start of every session. Add an account to edit it here.") {
                        Button { model.presentAddAccount() } label: { IconLabel("Add an account", symbol: "plus") }.buttonStyle(.key)
                    }
                }
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { pageSize = $0 }
    }

    // MARK: Page

    private func pageContent(_ id: String) -> some View {
        let ctx = ctx
        let ownCount = ctx.accounts.filter { !lib.isShared($0.id) }.count
        let sharedCount = ctx.accounts.count - ownCount
        let files = withFile
        let subtitle = "CLAUDE.md is the file each account reads at the start of every session. \(Words.plural(ctx.accounts.count, "account")): \(ownCount) with \(ownCount == 1 ? "its" : "their") own copy\(sharedCount > 0 ? ", \(sharedCount) reading Main's" : ""). \(Words.plural(files.count, "project")) add\(files.count == 1 ? "s" : "") \(files.count == 1 ? "its" : "their") own."
        return Page {
            Color.clear.frame(height: 6)
            PageHead("Instructions", subtitle: subtitle)
            tabs(id)
            Group {
                if stacked {
                    VStack(alignment: .leading, spacing: 28) {
                        editorColumn(id)
                        compareColumn(id)
                    }
                } else {
                    HStack(alignment: .top, spacing: 40) {
                        editorColumn(id).frame(maxWidth: .infinity)
                        compareColumn(id).frame(width: 340)
                    }
                }
            }
            .padding(.top, 22)
            projectsSection(files)
        }
    }

    private func tabs(_ id: String) -> some View {
        let ctx = ctx
        return HStack(spacing: 26) {
            ForEach(ctx.accounts.map(\.id), id: \.self) { account in
                let on = account == id
                Button { current = account } label: {
                    HStack(spacing: 7) {
                        ctx.avatar(account, 18)
                        Text(ctx.name(account)).font(.system(size: 13.5, weight: on ? .bold : .medium))
                        Text(lib.isShared(account) ? "uses Main's" : "its own").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Tone.faint)
                        if lib.isDirty(account) {
                            Circle().fill(Tone.warn).frame(width: 6, height: 6).padding(.leading, -2).help("Unsaved changes")
                        }
                    }
                    .foregroundStyle(on ? Tone.text : Tone.soft)
                    .padding(.top, 10).padding(.bottom, 11)
                    .overlay(alignment: .bottom) { if on { Rectangle().fill(Tone.accent).frame(height: 2).clipShape(Capsule()) } }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Tone.line).frame(height: 1) }
        .padding(.top, 22)
    }

    private func emphasis(_ lead: String, _ rest: String) -> AttributedString {
        var a = AttributedString(lead)
        a.font = .system(size: 13, weight: .semibold)
        a.foregroundColor = Tone.text
        var b = AttributedString(rest)
        b.foregroundColor = Tone.soft
        return a + b
    }

    private func modeNote(name: String, shared: Bool) -> AttributedString {
        var out = AttributedString()
        if shared {
            var a = AttributedString("\(name) reads ")
            a.foregroundColor = Tone.soft
            var path = AttributedString("\(ctx.cliDir(ctx.mainID))/CLAUDE.md")
            path.font = .system(size: 12, design: .monospaced)
            path.foregroundColor = Tone.soft
            var c = AttributedString(" through a link.")
            c.foregroundColor = Tone.soft
            out = a + path + c
        } else {
            out = AttributedString("\(name) reads its own file. Switching to Main's moves this copy to the Trash.")
            out.foregroundColor = Tone.soft
        }
        return out
    }

    // MARK: Editor column

    private func editorColumn(_ id: String) -> some View {
        let ctx = ctx
        let shared = lib.isShared(id)
        let isMain = ctx.isMain(id)
        let name = ctx.name(id)
        return VStack(alignment: .leading, spacing: 0) {
            if isMain {
                let readers = ctx.accounts.map(\.id).filter { lib.isShared($0) }
                HStack(spacing: 14) {
                    Text(emphasis("The source file. ", "An account set to \"Uses Main's\" reads this one directly."))
                        .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    HStack(spacing: 8) {
                        if readers.isEmpty { Text("No other account reads it") } else {
                            Text("Read by")
                            HStack(spacing: -5) {
                                ForEach(readers, id: \.self) { ctx.avatar($0, 18).overlay(Circle().strokeBorder(Tone.shell, lineWidth: 2)) }
                            }
                            Text(ctx.names(readers).replacingOccurrences(of: ", ", with: " and "))
                        }
                    }
                    .font(.system(size: 13)).foregroundStyle(Tone.soft).fixedSize()
                }
                .frame(minHeight: 28).padding(.bottom, 12)
            } else {
                HStack(spacing: 14) {
                    Seg(items: [.init(id: false, title: "Its own copy"), .init(id: true, title: "Uses Main's")], selection: Binding(get: { shared }, set: { setMode(id, shared: $0) }))
                    Text(modeNote(name: name, shared: shared))
                        .font(.system(size: 13)).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 28).padding(.bottom, 12)
            }
            if shared {
                Banner(symbol: "lock", title: "Read only. \(name) reads Main's file.", text: "Whatever you change in Main's file shows up here at once. To write rules only \(name) should follow, give it its own copy. Main's file stays as it is.") {
                    HStack(spacing: 8) {
                        Button("Edit Main's file") { current = ctx.mainID }.buttonStyle(.line)
                        Button("Make its own copy") { presentMakeOwn(id) }.buttonStyle(.capsule)
                    }
                }
                .padding(.bottom, 12)
            }
            editor(id, shared: shared)
        }
    }

    private func editor(_ id: String, shared: Bool) -> some View {
        let ctx = ctx
        let text = lib.currentText(id, mainID: ctx.mainID)
        let dirty = lib.isDirty(id)
        let dir = (shared ? ctx.cliDir(ctx.mainID) : ctx.cliDir(id)) + "/"
        let height = stacked ? min(420, max(280, pageSize.height - 460)) : min(500, max(300, pageSize.height - 430))
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "doc.text").font(.system(size: 14, weight: .medium)).foregroundStyle(Tone.faint)
                    Text("CLAUDE.md").font(.system(size: 13.5, weight: .semibold))
                }
                Text(dir).font(.system(size: 12, design: .monospaced)).foregroundStyle(Tone.faint).lineLimit(1)
                Spacer(minLength: 8)
                statusLabel(id, dirty: dirty)
                if dirty {
                    Button("Revert") { revert(id) }.buttonStyle(.quietSmall)
                    Button("Save") { save(id) }.buttonStyle(.keySmall).keyboardShortcut("s", modifiers: .command)
                }
                EllipsisMenu {
                    Button("Open in your editor", systemImage: "arrow.up.right.square") { openFile(id) }
                    Button("Show in Finder", systemImage: "folder") { revealFile(id) }
                    Button("Copy the path", systemImage: "doc.on.doc") { copyPath(id) }
                    Divider()
                    Button("See earlier versions", systemImage: "clock.arrow.circlepath") { model.selection = .backups }
                }
            }
            .padding(.leading, 16).padding(.trailing, 8).frame(height: 44)
            .overlay(alignment: .bottom) { Rectangle().fill(Tone.line).frame(height: 1) }
            MarkdownEditor(
                text: Binding(
                    get: { lib.currentText(id, mainID: ctx.mainID) },
                    set: { if !lib.isShared(id) { lib.drafts[id] = $0 } }
                ),
                readOnly: shared, focusRequest: focusRequest
            )
            .id(id)
            .frame(height: height)
            .clipped()
            HStack(spacing: 10) {
                Text("\(Words.plural(lineCount(text), "line")) · \(text.utf16.count) characters")
                if !shared && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ForEach(Snippet.allCases, id: \.self) { snippet in
                        Chip(title: snippet.title) { insert(snippet, into: id) }
                    }
                }
                Spacer(minLength: 8)
                Text(shared ? "Changes in Main's file appear here at once." : "Saving backs up the current file first. \u{2318}S saves.")
            }
            .font(.system(size: 12.5)).foregroundStyle(Tone.faint)
            .padding(.horizontal, 16).frame(height: 40)
            .overlay(alignment: .top) { Rectangle().fill(Tone.line).frame(height: 1) }
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Tone.row))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder
    private func statusLabel(_ id: String, dirty: Bool) -> some View {
        if lib.isShared(id) {
            HStack(spacing: 6) {
                Image(systemName: "lock").font(.system(size: 12, weight: .medium))
                Text("Read only")
            }
            .font(.system(size: 12.5)).foregroundStyle(Tone.soft)
        } else if dirty {
            StatusLabel("Edited, not saved", mood: .amber)
        } else if lib.instructionAge[id] == nil {
            Text(model.libraryFiles.loaded ? "No file yet" : "Reading").font(.system(size: 12.5)).foregroundStyle(Tone.faint)
        } else {
            let age = lib.instructionAge[id] ?? 0
            let when = Words.ago(minutes: age).replacingOccurrences(of: "Today, ", with: "today at ").replacingOccurrences(of: "Yesterday, ", with: "yesterday at ")
            StatusLabel("Saved" + (age == 0 ? "" : ", changed " + when), mood: .green)
        }
    }

    private func lineCount(_ text: String) -> Int {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return 0 }
        var trimmed = text
        while trimmed.hasSuffix("\n") { trimmed.removeLast() }
        return trimmed.split(separator: "\n", omittingEmptySubsequences: false).count
    }

    // MARK: Snippets

    enum Snippet: CaseIterable {
        case language, commit, code

        var title: String {
            switch self {
            case .language: return "Language"
            case .commit: return "Commit style"
            case .code: return "Code style"
            }
        }

        var text: String {
            switch self {
            case .language: return "# How I work\n\n- Answer in English, whatever language I write in.\n"
            case .commit: return "# Commits\n\n- Small commits, a lowercase subject, no AI attribution.\n"
            case .code: return "# Code\n\n- Keep functions short. Tests for behaviour that can break.\n"
            }
        }
    }

    private func insert(_ snippet: Snippet, into id: String) {
        let current = lib.currentText(id, mainID: ctx.mainID)
        var base = current
        if !base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            while base.hasSuffix("\n") { base.removeLast() }
            base += "\n\n"
        } else {
            base = ""
        }
        lib.drafts[id] = base + snippet.text
        focusRequest += 1
    }

    // MARK: Writes

    private func filePath(_ id: String) -> String? { ctx.files.instructionsPath(id) }

    private func openFile(_ id: String) {
        if let path = filePath(id) { ctx.files.open(path) } else { ctx.notify("\(ctx.name(id)) has no CLAUDE.md to open yet.") }
    }

    private func revealFile(_ id: String) {
        if let path = filePath(id) { ctx.files.reveal(path) } else { ctx.notify("\(ctx.name(id)) has no CLAUDE.md to show yet.") }
    }

    private func copyPath(_ id: String) {
        let text = filePath(id).map(ctx.files.shown) ?? "\(ctx.cliDir(id))/CLAUDE.md"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        ctx.notify("Path copied")
    }

    private func save(_ id: String) {
        guard let draft = lib.drafts[id] else { return }
        let name = ctx.name(id)
        Task {
            if await ctx.files.saveInstructions(id, text: draft, message: "Saved the instructions of \(name). The old file was backed up first.") {
                lib.drafts[id] = nil
            }
        }
    }

    private func revert(_ id: String) {
        lib.drafts[id] = nil
        ctx.notify("Went back to the saved file.")
    }

    private func setMode(_ id: String, shared: Bool) {
        let ctx = ctx
        let name = ctx.name(id)
        if shared, !lib.isShared(id) {
            let lines = lineCount(lib.claudeMd[id] ?? "")
            ctx.confirm(
                symbol: "link", title: "Make \(name) read Main's instructions?",
                body: "\(name) will read Main's file from now on. Its own file (\(Words.plural(lines, "line"))) moves to the Trash, where you can get it back.\(lib.isDirty(id) ? " The edits you have not saved are dropped." : "")",
                ok: "Use Main's"
            ) {
                Task {
                    // The unsaved edits are only dropped when the switch happened.
                    if await ctx.files.shareInstructions(id) { lib.drafts[id] = nil }
                }
            }
        } else if !shared, lib.isShared(id) {
            presentMakeOwn(id)
        }
    }

    private func presentMakeOwn(_ id: String) {
        let ctx = ctx
        let name = ctx.name(id)
        ctx.confirm(
            symbol: "doc.on.doc", title: "Give \(name) its own instructions?",
            body: "\(name) stops reading Main's file and gets a copy of it that only \(name) reads. Changes in Main no longer reach it. Main's file stays as it is.",
            ok: "Make its own copy"
        ) { Task { await ctx.files.makeInstructionsOwn(id) } }
    }

    private func writeText(_ id: String, _ text: String, _ message: String) {
        let wasShared = lib.isShared(id)
        Task {
            if wasShared, !(await ctx.files.makeInstructionsOwn(id)) { return }
            if await ctx.files.saveInstructions(id, text: text, message: message) { lib.drafts[id] = nil }
        }
    }

    // MARK: Compare

    private func otherID(for id: String) -> String? {
        let ctx = ctx
        let ids = ctx.accounts.map(\.id)
        if let choice = compareChoice[id], choice != id, ids.contains(choice) { return choice }
        func source(_ x: String) -> String { lib.isShared(x) ? ctx.mainID : x }
        return ids.first { $0 != id && source($0) != source(id) } ?? ids.first { $0 != id }
    }

    private enum Op: Hashable, Sendable {
        case same(String), removed(String), added(String)
    }

    private struct DiffInput: Equatable, Sendable {
        var account: String
        var other: String
        var mine: String
        var theirs: String
    }

    private struct Diff: Sendable {
        var other: String
        var ops: [Op]
        var added: [String] { ops.compactMap { if case .added(let s) = $0 { return s } else { return nil } } }
        var removed: [String] { ops.compactMap { if case .removed(let s) = $0 { return s } else { return nil } } }
    }

    private nonisolated static func contentLines(_ text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            var s = String(line)
            while s.last?.isWhitespace == true { s.removeLast() }
            return s
        }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    private nonisolated static func lcs(_ a: [String], _ b: [String]) -> [Op] {
        let n = a.count, m = b.count
        var table = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        if n > 0, m > 0 {
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
                }
            }
        }
        var ops: [Op] = []
        var i = 0, j = 0
        while i < n, j < m {
            if a[i] == b[j] { ops.append(.same(a[i])); i += 1; j += 1 }
            else if table[i + 1][j] >= table[i][j + 1] { ops.append(.removed(a[i])); i += 1 }
            else { ops.append(.added(b[j])); j += 1 }
        }
        while i < n { ops.append(.removed(a[i])); i += 1 }
        while j < m { ops.append(.added(b[j])); j += 1 }
        return ops
    }

    private func diffInput(_ id: String) -> DiffInput? {
        guard let other = otherID(for: id) else { return nil }
        return DiffInput(account: id, other: other, mine: lib.currentText(id, mainID: ctx.mainID), theirs: lib.savedText(other, mainID: ctx.mainID))
    }

    @concurrent
    private nonisolated static func compare(_ input: DiffInput) async -> Diff {
        Diff(other: input.other, ops: lcs(contentLines(input.mine), contentLines(input.theirs)))
    }

    private func compareColumn(_ id: String) -> some View {
        let ctx = ctx
        let others = ctx.accounts.map(\.id).filter { $0 != id }
        let chosen = otherID(for: id)
        return VStack(alignment: .leading, spacing: 0) {
            Text("COMPARE WITH").tracking(0.5).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Tone.faint)
            Rectangle().fill(Tone.line).frame(height: 1).padding(.top, 8).padding(.bottom, 10)
            Menu {
                ForEach(others, id: \.self) { other in
                    Button((ctx.name(other)) + (lib.isShared(other) ? ", reads Main's" : "")) { compareChoice[id] = other }
                }
            } label: {
                HStack {
                    Text(chosen.map { ctx.name($0) + (lib.isShared($0) ? ", reads Main's" : "") } ?? "Nothing to compare")
                        .font(.system(size: 13.5)).foregroundStyle(Tone.text)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Tone.faint)
                }
                .padding(.horizontal, 10).frame(height: 30).frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Tone.tile))
                .contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).disabled(others.isEmpty)
            diffPanel(id)
        }
    }

    /// The comparison is computed off the main thread, a moment after the typing stops.
    @ViewBuilder
    private func diffPanel(_ id: String) -> some View {
        if let input = diffInput(id) {
            VStack(alignment: .leading, spacing: 0) {
                if let compared, compared.input.account == input.account, compared.input.other == input.other {
                    // While it is behind the text, nothing in it can be applied.
                    diffResult(id, compared.diff).disabled(compared.input != input)
                } else {
                    Text("Comparing").font(.system(size: 13.5)).foregroundStyle(Tone.faint).padding(.top, 16)
                }
            }
            .task(id: input) {
                if compared?.input.account == input.account, compared?.input.other == input.other {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                guard !Task.isCancelled else { return }
                let diff = await Self.compare(input)
                guard !Task.isCancelled else { return }
                compared = (input, diff)
            }
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text("Nothing to compare yet").font(.system(size: 14, weight: .semibold))
                Text("Add another account to compare its file with this one.").font(.system(size: 13.5)).foregroundStyle(Tone.soft)
            }
            .padding(.top, 16)
        }
    }

    private func diffResult(_ id: String, _ result: Diff) -> some View {
        let ctx = ctx
        return VStack(alignment: .leading, spacing: 0) {
            let a = ctx.name(id), o = ctx.name(result.other)
            let sameSource = (lib.isShared(id) ? ctx.mainID : id) == (lib.isShared(result.other) ? ctx.mainID : result.other)
            if result.added.isEmpty && result.removed.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text(sameSource ? "The same file" : "Identical").font(.system(size: 14, weight: .semibold)).foregroundStyle(Tone.text)
                    Text(sameSource ? "\(a) and \(o) both read Main's file." : "\(a) and \(o) have the same lines. Blank lines are ignored.")
                        .font(.system(size: 13.5)).foregroundStyle(Tone.soft).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 16).padding(.bottom, 4)
            } else {
                HStack(spacing: 8) {
                    if !result.added.isEmpty { Tag("+\(result.added.count) only in \(o)", mood: .green) }
                    if !result.removed.isEmpty { Tag("-\(result.removed.count) only in \(a)", mood: .red) }
                }
                .padding(.top, 12).padding(.bottom, 10)
                diffBox(result)
                VStack(alignment: .leading, spacing: 5) {
                    Button { copyInto(id, result) } label: { IconLabel("Copy \(o)'s into \(a)", symbol: "doc.on.doc").frame(maxWidth: .infinity, alignment: .leading) }.buttonStyle(.line)
                    Text("Replaces the whole file with \(o)'s, line for line.").font(.system(size: 12.5)).foregroundStyle(Tone.faint).padding(.horizontal, 2).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 14)
                VStack(alignment: .leading, spacing: 5) {
                    Button { addMissing(id, result) } label: { IconLabel("Add the missing lines", symbol: "plus").frame(maxWidth: .infinity, alignment: .leading) }
                        .buttonStyle(.line).disabled(result.added.isEmpty)
                    Text(result.added.isEmpty ? "\(a) already has every line of \(o)'s." : "Adds the \(Words.plural(result.added.count, "line")) only in \(o) at the end, and keeps the rest.")
                        .font(.system(size: 12.5)).foregroundStyle(Tone.faint).padding(.horizontal, 2).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 12)
                Text("Both back up \(a)'s file first and can be undone.").font(.system(size: 12.5)).foregroundStyle(Tone.faint).padding(.top, 12)
            }
        }
    }

    private func diffBox(_ result: Diff) -> some View {
        let ops = result.ops
        let keep: [Bool] = ops.indices.map { i in
            if case .same = ops[i] {
                let before: Bool = i > 0 && { if case .same = ops[i - 1] { return false } else { return true } }()
                let after: Bool = i + 1 < ops.count && { if case .same = ops[i + 1] { return false } else { return true } }()
                return before || after
            }
            return true
        }
        var rows: [(id: Int, kind: String, text: String)] = []
        var skipped = 0
        for (i, op) in ops.enumerated() {
            if !keep[i] { skipped += 1; continue }
            if skipped > 0 { rows.append((rows.count, "gap", Words.plural(skipped, "unchanged line"))); skipped = 0 }
            switch op {
            case .added(let s): rows.append((rows.count, "a", s))
            case .removed(let s): rows.append((rows.count, "r", s))
            case .same(let s): rows.append((rows.count, "c", s))
            }
        }
        if skipped > 0 { rows.append((rows.count, "gap", Words.plural(skipped, "unchanged line"))) }
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(rows, id: \.id) { row in
                    if row.kind == "gap" {
                        Text(row.text).font(.system(size: 11.5)).foregroundStyle(Tone.faint).padding(.leading, 24).padding(.vertical, 3)
                    } else {
                        HStack(alignment: .top, spacing: 0) {
                            Text(row.kind == "a" ? "+" : row.kind == "r" ? "-" : "").font(.system(size: 12, weight: .semibold, design: .monospaced)).frame(width: 24)
                            Text(row.text).font(.system(size: 12, design: .monospaced)).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundStyle(row.kind == "c" ? Tone.faint : Tone.text)
                        .padding(.trailing, 10)
                        .background(row.kind == "a" ? Tone.fineWash : row.kind == "r" ? Tone.dangerWash : .clear)
                        .padding(.vertical, 0.5)
                    }
                }
            }
            .padding(.vertical, 6)
        }
        .frame(maxHeight: 330)
        .fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Tone.tile))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func copyInto(_ id: String, _ result: Diff) {
        let ctx = ctx
        let a = ctx.name(id), o = ctx.name(result.other)
        let source = lib.savedText(result.other, mainID: ctx.mainID)
        let n = lineCount(source)
        ctx.confirm(
            symbol: "doc.on.doc", title: "Replace the instructions of \(a) with \(o)'s?",
            body: "\(a) gets the same \(Words.plural(n, "line")) as \(o). \(a)'s current file (\(Words.plural(lineCount(lib.currentText(id, mainID: ctx.mainID)), "line"))) is backed up first, and you can undo this.\(lib.isShared(id) ? " \(a) reads Main's file now, so this also gives it its own copy." : "")",
            ok: "Copy \(o)'s into \(a)"
        ) { writeText(id, source, "Copied \(o)'s instructions into \(a).") }
    }

    private func addMissing(_ id: String, _ result: Diff) {
        let ctx = ctx
        guard !result.added.isEmpty else { return }
        var current = lib.currentText(id, mainID: ctx.mainID)
        while current.last?.isWhitespace == true { current.removeLast() }
        let text = (current.isEmpty ? "" : current + "\n\n") + result.added.joined(separator: "\n") + "\n"
        writeText(id, text, "Added \(Words.plural(result.added.count, "line")) from \(ctx.name(result.other)) to \(ctx.name(id)).")
    }

    // MARK: Projects

    private struct ProjectFile {
        var lines: Int
        var days: Int
    }

    private func projectFile(_ project: WorkProject) -> ProjectFile {
        ProjectFile(lines: lineCount(project.instructionsText ?? ""), days: project.instructionsAgeDays ?? 0)
    }

    private func usersOf(_ project: String) -> [String] {
        var seen: [String] = []
        for session in model.workspace.sessions.sessions where session.project == project && !seen.contains(session.account) { seen.append(session.account) }
        return seen
    }

    private func projectsSection(_ files: [WorkProject]) -> some View {
        let without = projects.filter { !$0.hasInstructions }
        return VStack(alignment: .leading, spacing: 0) {
            SectionHead("In projects", count: "\(files.count)") {
                if !without.isEmpty {
                    Menu {
                        Section("Create a CLAUDE.md in") {
                            ForEach(without) { project in
                                Button(project.id, systemImage: "folder") {
                                    Task { await model.sessionFiles.createInstructions(in: project, fromMain: false) }
                                }
                            }
                        }
                    } label: { IconLabel("Add to a project", symbol: "plus") }
                        .menuStyle(.button).buttonStyle(.lineSmall).menuIndicator(.hidden).fixedSize()
                }
            }
            .padding(.bottom, 4)
            Text("A project's CLAUDE.md adds to the account file, it does not replace it. Claude reads the account's file first, then the one in the project folder, whichever account opens it.")
                .font(.system(size: 13.5)).foregroundStyle(Tone.soft).frame(maxWidth: 760, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2).padding(.bottom, 8)
            if files.isEmpty, !model.sessionFiles.loaded {
                Text("Reading your projects. One moment.")
                    .font(.system(size: 13.5)).foregroundStyle(Tone.soft).padding(.horizontal, 10).padding(.vertical, 12)
            } else if files.isEmpty {
                Text("No project has its own CLAUDE.md yet. Add one when a project needs rules that the account file should not carry.")
                    .font(.system(size: 13.5)).foregroundStyle(Tone.soft).padding(.horizontal, 10).padding(.vertical, 12)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(files.enumerated()), id: \.element.id) { index, project in
                        if index > 0 { RowRule() }
                        projectRow(project)
                    }
                }
            }
        }
        .padding(.top, 34)
    }

    private func projectRow(_ project: WorkProject) -> some View {
        let ctx = ctx
        let file = projectFile(project)
        let open = openProjects.contains(project.id)
        let users = usersOf(project.id)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if open { openProjects.remove(project.id) } else { openProjects.insert(project.id) }
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Tone.faint)
                        .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 11)
                    ProjectTile(name: project.id, size: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(project.id).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        Text(project.path + "/CLAUDE.md").font(.system(size: 12.5, design: .monospaced)).foregroundStyle(Tone.faint).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 4) {
                        ForEach(users, id: \.self) { AccountDot(color: ctx.tint($0)) }
                    }
                    .frame(minWidth: 40, alignment: .trailing)
                    .help(users.isEmpty ? "" : ctx.names(users) + " worked here")
                    Text(Words.plural(file.lines, "line")).font(.system(size: 13).monospacedDigit()).foregroundStyle(Tone.soft).frame(minWidth: 60, alignment: .trailing)
                    Text(file.days == 0 ? "Today" : Words.ago(minutes: file.days * 1440)).font(.system(size: 13)).foregroundStyle(Tone.soft).frame(minWidth: 118, alignment: .leading)
                    Button("Open") {
                        if let folder = project.full { ctx.files.open(folder + "/CLAUDE.md") }
                    }
                    .buttonStyle(.capsuleSmall)
                }
                .frame(minHeight: 32)
                .rowSurface()
            }
            .buttonStyle(.plain)
            if open {
                CodeBox(text: AttributedString(project.instructionsText ?? "This file could not be read."), size: 12).padding(.leading, 62).padding(.trailing, 10).padding(.bottom, 12)
            }
        }
    }
}
