import SwiftUI
import ClaudeAccountsCore

/// Everything a match would add, by name, before anything runs.
struct MatchSheet: View {
    let model: AppModel
    var account: String
    var from: String
    var match: AccountMatch

    var body: some View {
        let name = model.accountLabel(account)
        SheetFrame(
            symbol: "plus.square.on.square", title: "Give \(name) what \(from) has",
            sub: "Terminal opens and adds these to \(name), one after another. Nothing it already has is changed or removed."
        ) {
            list("Plugins", match.plugins.map(\.name))
            list("MCP servers", match.servers.map(\.name))
            list("Marketplaces they come from, added first", match.marketplaces.map(\.name))
            if !match.byHand.isEmpty {
                heading("To add by hand", count: match.byHand.count)
                ForEach(match.byHand) { server in
                    Text("\(server.name): \(server.why).").font(.system(size: 12.5)).foregroundStyle(Tone.soft)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } footer: {
            Button("Cancel") { model.dismissCustom() }.buttonStyle(.capsuleSmall).keyboardShortcut(.cancelAction)
            Button("Add to \(name)") {
                model.dismissCustom()
                model.runMatch(match, into: account)
            }
            .buttonStyle(.keySmall).keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder private func list(_ title: String, _ names: [String]) -> some View {
        if !names.isEmpty {
            heading(title, count: names.count)
            Text(names.joined(separator: ", ")).font(.system(size: 13)).foregroundStyle(Tone.text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func heading(_ title: String, count: Int) -> some View {
        Text("\(title) (\(count))").font(.system(size: 12, weight: .semibold)).foregroundStyle(Tone.faint).padding(.top, 4)
    }
}
