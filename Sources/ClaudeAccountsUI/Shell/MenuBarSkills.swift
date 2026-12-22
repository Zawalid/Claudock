import SwiftUI
import ClaudeAccountsCore

/// The skills and plugins of one account, or of all, each with its switch.
struct MenuBarSkillsPage: View {
    let model: AppModel
    let accounts: [String]
    @Binding var query: String
    let showWindow: () -> Void

    var body: some View {
        let skills = model.menuBarSwitches(.skill, of: accounts, matching: query)
        let plugins = model.menuBarSwitches(.plugin, of: accounts, matching: query)
        let blocked = model.writeGate.busyReason
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(MenuBarInk.faint)
                TextField("Find a skill or plugin", text: $query).textFieldStyle(.plain).font(.system(size: 12))
            }
            .padding(.horizontal, 10).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(MenuBarInk.card))

            if model.legacyImportPending {
                Button(action: showWindow) {
                    Text("Finish setup in \(Brand.productName) to switch these").underline()
                }
                .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(MenuBarInk.dim)
            } else if let blocked {
                Text(blocked).font(.system(size: 11)).foregroundStyle(MenuBarInk.dim).fixedSize(horizontal: false, vertical: true)
            }

            if !model.libraryFiles.loaded {
                Text("Reading your skills").font(.system(size: 11.5)).foregroundStyle(MenuBarInk.dim).menuBarCard()
            } else if skills.isEmpty, plugins.isEmpty {
                Text(query.isEmpty ? "No skills or plugins here yet" : "Nothing matches \"\(query)\"")
                    .font(.system(size: 11.5)).foregroundStyle(MenuBarInk.dim).menuBarCard()
            }
            list("Your skills", skills, blocked: blocked != nil)
            list("Plugins", plugins, blocked: blocked != nil)
            if !skills.isEmpty || !plugins.isEmpty {
                Text("Quit the account's Claude Code sessions first. Backed up, and new sessions pick it up.")
                    .font(.system(size: 10.5)).foregroundStyle(MenuBarInk.faint)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 2)
            }
        }
    }

    @ViewBuilder private func list(_ title: String, _ rows: [AppModel.MenuBarSwitch], blocked: Bool) -> some View {
        if !rows.isEmpty {
            MenuBarSectionTitle(title: title, detail: "\(rows.filter(\.isOn).count) of \(rows.count) on")
            VStack(spacing: 0) {
                ForEach(rows) { row in
                    if row.id != rows.first?.id { MenuBarRule() }
                    MenuBarSwitchRow(model: model, row: row, blocked: blocked)
                }
            }
            .menuBarCard(vertical: 2)
        }
    }
}

private struct MenuBarSwitchRow: View {
    let model: AppModel
    let row: AppModel.MenuBarSwitch
    let blocked: Bool

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(row.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text(detail).font(.system(size: 10.5)).foregroundStyle(MenuBarInk.faint).lineLimit(1)
            }
            .opacity(row.isOn ? 1 : 0.6)
            Spacer(minLength: 6)
            Toggle(row.name, isOn: Binding(get: { row.isOn }, set: { on in Task { await model.flip(row, on: on) } }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(MenuBarInk.green)
                .disabled(blocked)
        }
        .padding(.vertical, 7)
        .help(row.detail)
    }

    /// On in some accounts and not others is said rather than shown as plain off.
    private var detail: String {
        guard !row.onIn.isEmpty, row.onIn.count < row.accounts.count else { return row.detail }
        return "On in \(row.onIn.map { model.accountLabel($0) }.joined(separator: " and ")) only"
    }
}
