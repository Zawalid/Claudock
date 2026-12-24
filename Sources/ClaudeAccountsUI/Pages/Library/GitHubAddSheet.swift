import SwiftUI
import ClaudeAccountsCore

extension AppModel {
    /// The "Add from GitHub" dialog, from the Skills and Plugins pages and from the command palette.
    func presentAddFromGitHub() {
        let github = GitHubAddModel(app: self)
        present { GitHubAddSheet(ctx: LibraryContext(model: self), model: github) }
    }
}

/// Paste a link, see what is in it and what it runs, pick what to add and where.
struct GitHubAddSheet: View {
    let ctx: LibraryContext
    @Bindable var model: GitHubAddModel

    @State private var looking: Task<Void, Never>?
    @FocusState private var typing: Bool

    var body: some View {
        switch model.step {
        case .link, .looking: paste
        case .found: review
        case .adding, .done: progress
        }
    }

    // MARK: The link

    private var paste: some View {
        SheetFrame(symbol: "link", title: "Add from GitHub", sub: "Paste a link to a skill or a plugin.") {
            FormField(label: "Link", hint: "A repository, one folder in it, or the /plugin line from its README. Public repositories only.") {
                TextField("github.com/owner/repository", text: $model.address)
                    .dialogField(mono: true)
                    .focused($typing)
                    .disabled(model.step == .looking)
                    .onSubmit(look)
            }
            if model.step == .looking {
                SheetProgress(text: "Downloading a copy and looking inside")
            } else if let problem = model.problem {
                SheetNote(text: problem, kind: .warn)
            } else {
                SheetNote(text: "\(Brand.productName) downloads a copy to look at. Nothing in it is run, and nothing is added until you choose.")
            }
        } footer: {
            Button("Cancel", action: close).buttonStyle(.capsuleSmall).keyboardShortcut(.cancelAction)
            Button("Look inside", action: look).buttonStyle(.keySmall).keyboardShortcut(.defaultAction)
                .disabled(model.step == .looking || model.address.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .onAppear { typing = true }
    }

    private func look() {
        guard model.step == .link else { return }
        looking = Task { await model.look() }
    }

    private func close() {
        looking?.cancel()
        ctx.dismiss()
    }

    // MARK: What is in it

    private var review: some View {
        SheetFrame(symbol: "shippingbox", title: model.link?.slug ?? "GitHub", sub: "\(found). Nothing has been added yet.") {
            if !model.plugins.isEmpty, !model.skills.isEmpty {
                TabBar(
                    items: [
                        .init(id: GitHubAddModel.Showing.plugins, title: "Plugins", count: "\(model.plugins.count)"),
                        .init(id: GitHubAddModel.Showing.skills, title: "Skills", count: "\(model.skills.count)"),
                    ],
                    selection: $model.showing
                )
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(model.items) { item in
                    RepoItemRow(item: item, on: model.picked.contains(item.id)) { model.toggle(item) }
                        .overlay(alignment: .bottom) { Rectangle().fill(Tone.line).frame(height: 1) }
                }
            }
            FormField(label: "Put it on") {
                AccountPicker(ctx: ctx, selection: $model.accounts) { id in
                    let account = ctx.model.account(id: id)
                    return account?.isDefault == false && (account?.cliConfigDir ?? "").isEmpty ? "No Claude Code folder" : nil
                }
            }
            .padding(.top, 6)
            if let problem = model.problem { SheetNote(text: problem, kind: .warn) }
        } footer: {
            Text(how).font(.system(size: 12.5)).foregroundStyle(Tone.faint).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Cancel", action: close).buttonStyle(.capsuleSmall).keyboardShortcut(.cancelAction)
            Button(action) {
                Task {
                    // A copy says so in a toast with Undo; installs stay here to show what each command answered.
                    if await model.add(), model.results.isEmpty { ctx.dismiss() }
                }
            }
            .buttonStyle(.keySmall).keyboardShortcut(.defaultAction).disabled(!model.canAdd)
        }
    }

    private var found: String {
        let plugins = model.plugins.count
        let skills = model.skills.count
        return [plugins > 0 ? Words.plural(plugins, "plugin") : nil, skills > 0 ? Words.plural(skills, "skill") : nil]
            .compactMap { $0 }.joined(separator: " and ")
    }

    private var how: String {
        if !model.installs { return "Copied into the account." }
        return model.claude == nil ? "Claude Code was not found on this Mac, so plugins cannot be installed." : "Claude Code installs it."
    }

    private var action: String {
        let ids = ctx.accounts.map(\.id).filter { model.accounts.contains($0) }
        let whom = ids.isEmpty ? "" : ids.count > 2 ? "\(ids.count) accounts" : ctx.names(ids)
        if model.installs { return whom.isEmpty ? "Install" : "Install on \(whom)" }
        let count = model.chosen.count
        let what = count > 1 ? "Add \(Words.plural(count, model.showing == .skills ? "skill" : "plugin"))" : "Add"
        return whom.isEmpty ? what : "\(what) to \(whom)"
    }

    // MARK: Installing

    private var progress: some View {
        SheetFrame(symbol: "shippingbox", title: model.link?.slug ?? "GitHub", sub: outcome, scrollTo: model.results.count) {
            ForEach(model.results) { result in
                HStack(alignment: .top, spacing: 10) {
                    Symbol(result.ok ? "checkmark.circle.fill" : Glyph.warn, size: 12)
                        .foregroundStyle(result.ok ? Tone.fine : Tone.danger)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        if !result.command.isEmpty {
                            Text(result.command).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Tone.text)
                        }
                        Text("\(result.account): \(result.message)").font(.system(size: 12.5)).foregroundStyle(Tone.soft)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    Spacer(minLength: 0)
                }
                .id(result.id + 1)
                .accessibilityElement(children: .combine)
            }
            if let running = model.running { SheetProgress(text: running) }
        } footer: {
            if model.step == .done {
                if model.results.contains(where: \.ok) {
                    Text("Sessions already open need to be restarted to see it.").font(.system(size: 12.5)).foregroundStyle(Tone.faint)
                    Spacer(minLength: 0)
                }
                Button("Done", action: close).buttonStyle(.keySmall).keyboardShortcut(.defaultAction)
            } else {
                Text("This can take a minute.").font(.system(size: 12.5)).foregroundStyle(Tone.faint)
                Spacer(minLength: 0)
            }
        }
    }

    private var outcome: String {
        if model.step == .adding { return "Installing." }
        let failed = model.results.filter { !$0.ok }.count
        return failed == 0 ? "Installed." : "\(Words.plural(failed, "step")) did not work."
    }
}

/// One thing found, with what it runs written out before anything is added.
struct RepoItemRow: View {
    let item: RepoItem
    let on: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Button(action: toggle) { TickBox(on: on).contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .disabled(item.problem != nil)
                .opacity(item.problem == nil ? 1 : 0.4)
                .padding(.top, 2)
                .accessibilityLabel(item.name)
                .accessibilityAddTraits(on ? .isSelected : [])
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Tone.text)
                if !item.about.isEmpty {
                    Text(item.about).font(.system(size: 12.5)).foregroundStyle(Tone.soft).lineLimit(3)
                }
                if let problem = item.problem {
                    Text(problem).font(.system(size: 12.5)).foregroundStyle(Tone.danger)
                }
                what
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onTapGesture { if item.problem == nil { toggle() } }
    }

    @ViewBuilder private var what: some View {
        if let warning = item.warning {
            HStack(spacing: 5) {
                Symbol(Glyph.warn, size: 11)
                Text(warning).font(.system(size: 12.5, weight: .medium))
            }
            .foregroundStyle(Tone.warn)
            .padding(.top, 2)
        }
        if let unseen = item.unseen {
            Text(unseen).font(.system(size: 12.5)).foregroundStyle(Tone.soft)
        }
        if !item.runs.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(item.runs.enumerated()), id: \.offset) { _, run in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(run.when).font(.system(size: 11.5)).foregroundStyle(Tone.faint).frame(width: 128, alignment: .leading)
                        Text(run.what).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Tone.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .textSelection(.enabled)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Tone.tile))
            .padding(.top, 3)
        }
        if !item.scripts.isEmpty {
            Text("Scripts Claude may ask to run: \(item.scripts.prefix(6).joined(separator: ", "))\(item.scripts.count > 6 ? " and \(item.scripts.count - 6) more" : "")")
                .font(.system(size: 12.5)).foregroundStyle(Tone.soft)
        }
        if item.warning == nil, item.scripts.isEmpty, item.problem == nil {
            Text("Instructions only. Nothing in it runs by itself.").font(.system(size: 12.5)).foregroundStyle(Tone.faint)
        }
    }
}
