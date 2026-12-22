import SwiftUI

/// What Claude said about each account's limits, and what each one used lately.
struct LimitsPage: View {
    let model: AppModel

    private var watch: WatchStore { model.workspace.watch }

    var body: some View {
        Page {
            if model.accounts.isEmpty {
                PageHead("Limits", subtitle: "No account yet.")
                EmptyNote(
                    symbol: "gauge.with.needle", title: "Limits come with an account",
                    text: "Once an account is added, you see what Claude said about its limits and what it used lately."
                ) {
                    Button { model.presentAddAccount() } label: { WatchActionLabel(symbol: Glyph.plus, title: "Add an account") }
                        .buttonStyle(.key)
                }
            } else if watch.measured {
                LimitsReal(model: model)
            } else {
                PageHead("Limits", subtitle: "Nothing to show yet.")
                EmptyNote(
                    symbol: "gauge.with.needle", title: "Reading the logs",
                    text: "The app is counting what each account spent and looking for limit messages. This takes a moment the first time."
                )
            }
        }
    }
}
