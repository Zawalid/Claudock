import SwiftUI
import ClaudeAccountsCore

/// Small views of an account by its id, for pages that hold only ids.
struct AccountDot: View {
    var color: Color
    var size: CGFloat = 8
    var body: some View { Circle().fill(color).frame(width: size, height: size) }
}

extension AppModel {
    /// The colour of an account.
    func tint(_ id: String) -> Color {
        account(id: id).map { AccountColor.resolve(for: $0).color } ?? Tone.graphite
    }

    func accountLabel(_ id: String) -> String { account(id: id)?.label ?? id }

    /// The account's badge circle.
    @ViewBuilder
    func avatar(_ id: String, size: CGFloat = 20) -> some View {
        if let account = account(id: id) { Avatar(account: account, size: size) } else { Circle().fill(Tone.chosen).frame(width: size, height: size) }
    }

    /// The Claude app icon with the account's badge.
    @ViewBuilder
    func appIcon(_ id: String, size: CGFloat = 40) -> some View {
        if let account = account(id: id) { AppIconBadge(account: account, size: size, ring: Tone.shell) } else { EmptyView() }
    }
}
