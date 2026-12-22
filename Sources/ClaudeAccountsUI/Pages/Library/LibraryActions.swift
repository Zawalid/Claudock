import SwiftUI
import ClaudeAccountsCore

// What the buttons and menus of the library pages do: the files model changes the folders, and `claude` runs in Terminal
// for what only it can do.

extension LibraryContext {
    // MARK: Dialogs

    /// A question with a Cancel and a confirming button.
    func confirm(symbol: String = "questionmark.circle", title: String, body: String, ok: String, danger: Bool = false, onOk: @escaping @MainActor () -> Void) {
        let model = self.model
        model.present {
            SheetFrame(symbol: symbol, danger: danger, title: title, sub: nil) {
                Text(body).font(.system(size: 13)).foregroundStyle(Tone.soft).fixedSize(horizontal: false, vertical: true)
            } footer: {
                Button("Cancel") { model.dismissCustom() }.buttonStyle(.capsuleSmall).keyboardShortcut(.cancelAction)
                Button(ok) { model.dismissCustom(); onOk() }
                    .buttonStyle(danger ? .keyDanger : .keySmall).keyboardShortcut(.defaultAction)
            }
        }
    }

    func present<Content: View>(@ViewBuilder _ content: () -> Content) { model.present(content) }
    func dismiss() { model.dismissCustom() }

    var files: LibraryFilesModel { model.libraryFiles }

    func showInFinder(_ path: String) { files.reveal(files.expanded(path)) }

    /// Opens the file of an item in the owner's editor: a skill's SKILL.md, or the agent or command file.
    func openInEditor(_ item: LibraryItem) {
        guard let holder = (accounts.map(\.id)).first(where: { item.has[$0] == .own }) ?? holders(item.has).first, let path = item.paths[holder] else { return }
        files.open(item.kind == .skill ? path + "/SKILL.md" : path)
    }

    /// Whether an item can be shared with Main: commands cannot, because the engine shares only skills and the agents folder.
    func canShare(_ item: LibraryItem) -> Bool { files.canShare(item) }

    // MARK: Skills, agents and commands

    func addCopy(_ item: LibraryItem, to account: String) {
        Task { await files.addCopies([item], to: account) }
    }

    func copy(_ items: [LibraryItem], to account: String) {
        let todo = items.filter { $0.has[account] == nil }
        Task { await files.addCopies(todo, to: account) }
    }

    func shareMains(_ item: LibraryItem, with account: String) {
        if item.has[account] == .own || item.kind == .agent { confirmShare(item, with: account) } else { Task { await files.share([item], with: account) } }
    }

    func share(_ items: [LibraryItem], with account: String) {
        let todo = items.filter { $0.has[mainID] == .own && $0.has[account] != .shared }
        let own = todo.filter { $0.has[account] == .own }.map(\.name)
        // Sharing moves the account's own copies to the Trash, so it is asked about first.
        guard !own.isEmpty else {
            Task { await files.share(todo, with: account) }
            return
        }
        confirm(
            symbol: "link", title: "Share Main's \(Words.plural(todo.count, "skill")) with \(name(account))?",
            body: "\(name(account)) has its own copy of \(own.joined(separator: ", ")). \(own.count == 1 ? "It moves" : "They move") to the Trash, and \(name(account)) reads Main's from now on.",
            ok: "Share"
        ) { Task { await files.share(todo, with: account) } }
    }

    func makeOwnCopy(_ item: LibraryItem, on account: String) {
        if item.kind == .agent {
            confirm(
                symbol: "doc.on.doc", title: "Give \(name(account)) its own agents?",
                body: "Agents are kept as one folder, so \(name(account)) gets its own copy of every agent that Main has. Main is not changed.",
                ok: "Copy"
            ) { Task { await files.makeOwn(item, on: account) } }
        } else {
            Task { await files.makeOwn(item, on: account) }
        }
    }

    func removeCopy(_ item: LibraryItem, from account: String) {
        Task { await files.remove(item, from: account) }
    }

    /// Takes an item off an account, after a question when it holds a copy of its own.
    func removeFrom(_ item: LibraryItem, account: String) {
        let others = isMain(account) ? sharers(item.has) : []
        let body = others.isEmpty
            ? "Its copy in \(cliDir(account)) moves to the Trash, where you can get it back."
            : "\(names(others)) read\(others.count == 1 ? "s" : "") Main's copy. They will each get their own copy first, so only Main loses it."
        confirm(symbol: "trash", title: "Remove \(item.name) from \(name(account))?", body: body, ok: "Remove", danger: true) {
            removeCopy(item, from: account)
        }
    }

    func confirmShare(_ item: LibraryItem, with account: String) {
        confirm(
            symbol: "link", title: "Share Main's \(item.name) with \(name(account))?",
            body: "\(name(account)) will read Main's copy from now on. What it has of its own moves to the Trash, so nothing is lost."
                + (item.kind == .agent ? " Agents are shared as one folder, so this covers every agent, not only \(item.name)." : ""),
            ok: "Share"
        ) { Task { await files.share([item], with: account) } }
    }

    func confirmDeleteEverywhere(_ item: LibraryItem, then: @escaping @MainActor () -> Void) {
        confirm(
            symbol: "trash", title: "Delete \(item.name) from every account?",
            body: "It is moved to the Trash on \(names(holders(item.has))), where you can get it back.",
            ok: "Delete from all", danger: true
        ) {
            then()
            Task { await files.deleteEverywhere(item) }
        }
    }

    // MARK: Plugins

    func setPlugin(_ plugin: LibraryPlugin, account: String, on: Bool) {
        if plugin.present.contains(account) {
            Task { await model.pluginFiles.setEnabled(plugin, account: account, on: on) }
        } else if on {
            confirm(
                symbol: "arrow.down.circle", title: "Install \(plugin.name) on \(name(account))?",
                body: "It is not installed there yet. Terminal opens and runs claude plugin install for it.",
                ok: "Install"
            ) { model.runClaude(["plugin", "install", plugin.id], on: [account]) }
        }
    }

    func update(_ plugin: LibraryPlugin) {
        let ids = accounts.map(\.id).filter { plugin.outdated.contains($0) }
        confirm(
            symbol: "arrow.clockwise", title: "Update \(plugin.name)?",
            body: "Terminal opens and runs claude plugin update for it on \(names(ids)).",
            ok: "Update"
        ) { model.runClaude(["plugin", "update", plugin.id], on: ids) }
    }

    func updateAll() {
        let ids = accounts.map(\.id)
        let steps = lib.plugins.filter { !$0.market && $0.hasUpdate }.flatMap { plugin in
            ids.filter { plugin.outdated.contains($0) }.map { (account: $0, arguments: ["plugin", "update", plugin.id]) }
        }
        guard !steps.isEmpty else { return }
        let count = lib.plugins.filter { !$0.market && $0.hasUpdate }.count
        confirm(
            symbol: "arrow.clockwise", title: "Update \(Words.plural(count, "plugin"))?",
            body: "Terminal opens and runs claude plugin update for each, on every account that has it.",
            ok: "Update"
        ) { model.runClaude(steps) }
    }

    func confirmUninstall(_ plugin: LibraryPlugin) {
        confirm(
            symbol: "trash", title: "Uninstall \(plugin.name) everywhere?",
            body: "Terminal runs claude plugin uninstall for \(plugin.name) on \(names(accounts.map(\.id).filter { plugin.present.contains($0) })). Its skills and servers go with it.",
            ok: "Uninstall", danger: true
        ) {
            self.model.runClaude(["plugin", "uninstall", plugin.id], on: self.accounts.map(\.id).filter { plugin.present.contains($0) })
        }
    }

    // MARK: Sheets

    func presentNewSkill() { present { NewSkillSheet(ctx: self) } }
    func presentImportSkill() { present { ImportSkillSheet(ctx: self) } }
    func presentNewAgent(_ kind: ItemKind) { present { NewAgentSheet(ctx: self, kind: kind) } }
    func presentInstall(_ plugin: LibraryPlugin) { present { InstallPluginSheet(ctx: self, plugin: plugin) } }
    func presentAddMarketplace() { present { AddMarketplaceSheet(ctx: self) } }
    func presentAddServer() { present { LibraryAddServerSheet(ctx: self) } }
}

// MARK: - Menus

/// The menu of one cell of the skills matrix: what can be done with this skill on this account.
struct HoldingMenu: View {
    let ctx: LibraryContext
    var item: LibraryItem
    var account: String

    var body: some View {
        let state = item.has[account]
        let isMain = ctx.isMain(account)
        let name = ctx.name(account)
        let mainOwn = item.has[ctx.mainID] == .own
        Section("\(item.name) on \(name)") {
            switch state {
            case nil:
                Button("Add a copy to \(name)", systemImage: "doc.on.doc") { ctx.addCopy(item, to: account) }
                if !isMain && mainOwn && ctx.canShare(item) {
                    Button("Share Main's copy with \(name)", systemImage: "link") { ctx.shareMains(item, with: account) }
                }
            case .own:
                if !isMain && mainOwn && ctx.canShare(item) {
                    Button("Share Main's copy with \(name)", systemImage: "link") { ctx.confirmShare(item, with: account) }
                }
                Button("Show in Finder", systemImage: "folder") { ctx.showInFinder(ctx.path(item, on: account)) }
                Divider()
                Button("Remove from \(name)", systemImage: "trash", role: .destructive) { ctx.removeFrom(item, account: account) }
            case .shared:
                Button("Make it its own copy", systemImage: "doc.on.doc") { ctx.makeOwnCopy(item, on: account) }
                Button("Show Main's copy in Finder", systemImage: "folder") { ctx.showInFinder(ctx.path(item, on: ctx.mainID)) }
                Divider()
                Button("Remove from \(name)", systemImage: "xmark", role: .destructive) { ctx.removeCopy(item, from: account) }
            }
        }
    }
}

// MARK: - Dialogs

/// The footer of a form dialog: Cancel and a confirming button that is off until the form is complete.
private struct FormFooter: View {
    let ctx: LibraryContext
    var ok: String
    var enabled: Bool
    var hint: String?
    var action: () -> Void

    var body: some View {
        if let hint {
            Text(hint).font(.system(size: 12.5)).foregroundStyle(Tone.faint)
            Spacer(minLength: 0)
        }
        Button("Cancel") { ctx.dismiss() }.buttonStyle(.capsuleSmall).keyboardShortcut(.cancelAction)
        Button(ok, action: action).buttonStyle(.keySmall).keyboardShortcut(.defaultAction).disabled(!enabled)
    }
}

func libraryID(_ text: String) -> String {
    let lowered = text.trimmingCharacters(in: .whitespaces).lowercased()
    var out = ""
    var lastDash = true
    for scalar in lowered.unicodeScalars {
        if (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9") {
            out.unicodeScalars.append(scalar)
            lastDash = false
        } else if !lastDash {
            out.append("-")
            lastDash = true
        }
    }
    return out.hasSuffix("-") ? String(out.dropLast()) : out
}

struct NewSkillSheet: View {
    let ctx: LibraryContext
    @State private var name = ""
    @State private var detail = ""
    @State private var selection: Set<String> = []

    var body: some View {
        SheetFrame(symbol: "puzzlepiece.extension", title: "New skill", sub: "A skill is a folder with a SKILL.md. Claude reads it when the task fits.") {
            FormField(label: "Name", hint: "Lowercase words joined with dashes. It is also the folder name.") {
                TextField("release-notes", text: $name).dialogField()
            }
            FormField(label: "When should Claude use it?") {
                TextField("Write release notes from the commits since the last tag.", text: $detail, axis: .vertical)
                    .lineLimit(3...3).textFieldStyle(.plain).font(.system(size: 14))
                    .padding(10).frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Tone.tile))
            }
            FormField(label: "Put it on") { AccountPicker(ctx: ctx, selection: $selection) }
        } footer: {
            FormFooter(ctx: ctx, ok: "Create skill", enabled: !libraryID(name).isEmpty && !selection.isEmpty, hint: nil, action: create)
        }
        .onAppear { selection = [ctx.mainID] }
    }

    private func create() {
        let id = libraryID(name)
        guard !id.isEmpty else { return }
        let ids = ctx.accounts.map(\.id).filter { selection.contains($0) }
        let description = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { await ctx.files.create(kind: .skill, name: id, description: description, model: "", tools: "", on: ids) }
        ctx.dismiss()
    }
}

struct ImportSkillSheet: View {
    let ctx: LibraryContext
    @State private var chosen = ""
    @State private var chosenURL: URL?
    @State private var selection: Set<String> = []

    private var ready: Bool { !selection.isEmpty && chosenURL != nil && isValidLibraryName(chosen) }

    var body: some View {
        SheetFrame(
            symbol: "square.and.arrow.down", title: "Import a skill",
            sub: "A folder on this Mac that holds a SKILL.md. It is copied; the original is not changed."
        ) {
            VStack(spacing: 8) {
                Symbol("square.and.arrow.down", size: 22).foregroundStyle(Tone.faint)
                if let chosenURL {
                    Text(chosen).font(.system(size: 13.5, weight: .bold)).foregroundStyle(Tone.text)
                    Text(ctx.files.shown(chosenURL.path)).font(.system(size: 12, design: .monospaced)).foregroundStyle(Tone.faint).lineLimit(1).truncationMode(.middle)
                    if !isValidLibraryName(chosen) { Text("This folder name cannot be used as a skill name.").font(.system(size: 12.5)).foregroundStyle(Tone.danger) }
                } else {
                    Text("Choose the folder of a skill").font(.system(size: 13.5)).foregroundStyle(Tone.soft)
                }
                Button(chosen.isEmpty ? "Choose" : "Choose another") {
                    Task {
                        if let url = await ctx.files.chooseSkillFolder() {
                            chosenURL = url
                            chosen = url.lastPathComponent
                        }
                    }
                }.buttonStyle(.lineSmall).padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(22)
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Tone.lineStrong, lineWidth: 1.5))
            FormField(label: "Put it on") { AccountPicker(ctx: ctx, selection: $selection) }.padding(.top, 6)
        } footer: {
            FormFooter(ctx: ctx, ok: "Import", enabled: ready, hint: nil, action: importIt)
        }
        .onAppear { selection = [ctx.mainID] }
    }

    private func importIt() {
        guard let url = chosenURL else { return }
        let ids = ctx.accounts.map(\.id).filter { selection.contains($0) }
        let name = chosen
        Task { await ctx.files.importSkill(from: url, name: name, on: ids) }
        ctx.dismiss()
    }
}

struct NewAgentSheet: View {
    static let tools = ["Read", "Edit", "Write", "Grep", "Glob", "Bash", "WebFetch", "WebSearch", "Task"]
    static let models = ["Inherit", "Opus", "Sonnet", "Haiku"]

    let ctx: LibraryContext
    @State var kind: ItemKind
    @State private var name = ""
    @State private var detail = ""
    @State private var model = "Inherit"
    @State private var tools: Set<String> = ["Read", "Grep"]
    @State private var selection: Set<String> = []

    init(ctx: LibraryContext, kind: ItemKind) {
        self.ctx = ctx
        _kind = State(initialValue: kind)
    }

    var body: some View {
        SheetFrame(
            symbol: "person.crop.square", title: kind == .agent ? "New agent" : "New command",
            sub: kind == .agent ? "A helper with its own instructions that Claude can hand work to." : "A saved prompt you run by typing its name after a slash."
        ) {
            Seg(items: [.init(id: ItemKind.agent, title: "Agent"), .init(id: ItemKind.command, title: "Command")], selection: $kind)
            FormField(label: "Name") { TextField("release-checker", text: $name).dialogField() }
            FormField(label: "What is it for?") { TextField("Checks a release before it goes out.", text: $detail).dialogField() }
            if kind == .agent {
                FormField(label: "Model") {
                    Seg(items: Self.models.map { .init(id: $0, title: $0) }, selection: $model)
                }
                FormField(label: "Tools it may use") {
                    FlowLayout(spacing: 6) {
                        ForEach(Self.tools, id: \.self) { tool in
                            let on = tools.contains(tool)
                            Button { if on { tools.remove(tool) } else { tools.insert(tool) } } label: {
                                Text(tool).font(.system(size: 12.5, weight: on ? .semibold : .regular))
                                    .foregroundStyle(on ? Tone.accentLine : Tone.soft)
                                    .padding(.horizontal, 9).frame(height: 24)
                                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? Tone.accentWash : Tone.tile))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            FormField(label: "Put it on") { AccountPicker(ctx: ctx, selection: $selection) }
        } footer: {
            FormFooter(ctx: ctx, ok: kind == .agent ? "Create agent" : "Create command", enabled: !libraryID(name.trimmingCharacters(in: CharacterSet(charactersIn: "/"))).isEmpty && !selection.isEmpty && (kind != .agent || !tools.isEmpty), hint: kind == .agent && tools.isEmpty ? "Pick at least one tool" : nil, action: create)
        }
        .onAppear { selection = [ctx.mainID] }
    }

    private func create() {
        let id = libraryID(name.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
        guard !id.isEmpty else { return }
        let ids = ctx.accounts.map(\.id).filter { selection.contains($0) }
        let toolsText = Self.tools.filter { tools.contains($0) }.joined(separator: ", ")
        let description = detail.trimmingCharacters(in: .whitespaces)
        let chosenKind = kind
        let chosenModel = model
        Task { await ctx.files.create(kind: chosenKind, name: id, description: description, model: chosenModel, tools: toolsText, on: ids) }
        ctx.dismiss()
    }
}

struct InstallPluginSheet: View {
    let ctx: LibraryContext
    var plugin: LibraryPlugin
    @State private var selection: Set<String> = []

    var body: some View {
        let hasMcp = plugin.parts.contains("MCP")
        SheetFrame(symbol: "shippingbox", title: "Install \(plugin.name)", sub: "\(plugin.desc) From \(plugin.by), version \(plugin.version).") {
            FormField(label: "Install it on") {
                AccountPicker(ctx: ctx, selection: $selection) { plugin.present.contains($0) || plugin.installedOn.contains($0) ? "Already installed" : nil }
            }
            SheetNote(text: "It adds \(plugin.parts). \(hasMcp ? "You sign in to its server once on each account. " : "")Sessions that are open see it from the next one.")
        } footer: {
            FormFooter(ctx: ctx, ok: label, enabled: !selection.isEmpty, hint: "Opens Terminal and runs claude plugin install.", action: install)
        }
        .onAppear { selection = plugin.installedOn.contains(ctx.mainID) ? [] : [ctx.mainID] }
    }

    private var label: String {
        selection.isEmpty ? "Install" : "Install on \(selection.count == 1 ? ctx.name(selection.first ?? "") : "\(selection.count) accounts")"
    }

    private func install() {
        let ids = ctx.accounts.map(\.id).filter { selection.contains($0) }
        ctx.dismiss()
        ctx.model.runClaude(["plugin", "install", plugin.id], on: ids)
    }
}

struct AddMarketplaceSheet: View {
    let ctx: LibraryContext
    @State private var address = ""
    @State private var selection: Set<String> = []

    private var valid: Bool { address.trimmingCharacters(in: .whitespaces).count > 4 && address.contains("/") }

    var body: some View {
        SheetFrame(symbol: "globe", title: "Add a marketplace", sub: "A marketplace is a git repository that lists plugins. \(Brand.productName) checks it before it adds anything.") {
            FormField(label: "Address", hint: "Paste a repository link, or owner/repo for GitHub. Terminal checks it when it runs.") {
                TextField("github.com/owner/plugins", text: $address).dialogField(mono: true)
            }
            FormField(label: "Add it to") { AccountPicker(ctx: ctx, selection: $selection) }
        } footer: {
            FormFooter(ctx: ctx, ok: "Add marketplace", enabled: valid && !selection.isEmpty, hint: "Opens Terminal and runs claude plugin marketplace add.", action: add)
        }
        .onAppear { selection = [ctx.mainID] }
    }

    private func add() {
        let ids = ctx.accounts.map(\.id).filter { selection.contains($0) }
        ctx.dismiss()
        ctx.model.runClaude(["plugin", "marketplace", "add", address.trimmingCharacters(in: .whitespaces)], on: ids)
    }
}

struct LibraryAddServerSheet: View {
    enum Kind: Hashable { case command, url }
    let ctx: LibraryContext
    @State private var kind = Kind.command
    @State private var name = ""
    @State private var command = ""
    @State private var arguments = ""
    @State private var address = ""
    @State private var selection: Set<String> = []

    private var ready: Bool {
        !libraryID(name).isEmpty && !selection.isEmpty && (kind == .command ? !command.trimmingCharacters(in: .whitespaces).isEmpty : !address.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    var body: some View {
        SheetFrame(symbol: "point.3.connected.trianglepath.dotted", title: "Add a server", sub: "It starts the next time a session opens on the accounts you pick.") {
            Seg(items: [.init(id: Kind.command, title: "Command"), .init(id: Kind.url, title: "URL")], selection: $kind)
            FormField(label: "Name") { TextField("notes", text: $name).dialogField() }
            if kind == .command {
                HStack(alignment: .top, spacing: 12) {
                    FormField(label: "Command") { TextField("npx", text: $command).dialogField(mono: true) }
                    FormField(label: "Arguments") { TextField("-y @acme/notes-mcp", text: $arguments).dialogField(mono: true) }
                }
            } else {
                FormField(label: "Address", hint: "If it asks for a login, you sign in after it is added.") {
                    TextField("https://mcp.example.com/sse", text: $address).dialogField(mono: true)
                }
            }
            FormField(label: "Add it to") { AccountPicker(ctx: ctx, selection: $selection) }
        } footer: {
            FormFooter(ctx: ctx, ok: "Add server", enabled: ready, hint: "Opens Terminal and runs claude mcp add. Add secrets there.", action: add)
        }
        .onAppear { selection = [ctx.mainID] }
    }

    private func add() {
        let id = libraryID(name)
        guard !id.isEmpty else { return }
        let ids = ctx.accounts.map(\.id).filter { selection.contains($0) }
        var arguments = ["mcp", "add", "--scope", "user"]
        if kind == .url {
            arguments += ["--transport", "http", id, address.trimmingCharacters(in: .whitespaces)]
        } else {
            arguments += [id, "--", command.trimmingCharacters(in: .whitespaces)] + self.arguments.split(whereSeparator: \.isWhitespace).map(String.init)
        }
        ctx.dismiss()
        ctx.model.runClaude(arguments, on: ids)
    }
}
