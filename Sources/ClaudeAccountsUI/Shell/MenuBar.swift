import AppKit
import SwiftUI

/// The icon in the menu bar. It changes while an account is at a limit.
public struct MenuBarLabel: View {
    let model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        let limit = model.menuBarShowsLimit
        Image(systemName: limit ? "person.badge.clock.fill" : "person.2.fill")
            .accessibilityLabel(limit ? "\(Brand.productName), an account is at a limit" : Brand.productName)
    }
}

/// What the menu bar icon opens: where every account stands, which to use now, and the last conversations.
public struct MenuBarPanel: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        let cards = model.planCards
        let best = model.planBest(cards)
        VStack(alignment: .leading, spacing: 8) {
            if cards.isEmpty {
                Text(model.loadState == .loading ? "Reading your accounts" : "No accounts to show. Open \(Brand.productName) to set up.")
                    .font(.system(size: 13)).foregroundStyle(Tone.soft)
                    .padding(6)
            }
            if let best { bestButton(best) }
            // Many accounts scroll; a few stand in full.
            if cards.count > 3 {
                ScrollView { accountCards(cards) }.frame(height: 440)
            } else {
                accountCards(cards)
            }
            // What the window would say in its banner, for when it is closed.
            if let note = model.toast {
                Text(note).font(.system(size: 12)).foregroundStyle(Tone.warn)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
            }
            recent(preferred: best?.accountId)
            footer
        }
        .padding(10)
        .frame(width: 360)
        .background(Tone.shell)
        .foregroundStyle(Tone.text)
        .onAppear {
            model.startMenuBarWatch()
            Task { await model.refreshForMenuBar(panelOpened: true) }
        }
    }

    private func accountCards(_ cards: [AppModel.PlanCard]) -> some View {
        VStack(spacing: 8) {
            ForEach(cards) { card in
                MenuBarAccountCard(card: card, tint: model.tint(card.id)) { model.open(accountId: card.id) }
            }
        }
    }

    /// The one raised action. When it cannot be pressed it stays readable and says why instead.
    private func bestButton(_ best: AppModel.PlanBest) -> some View {
        let off = best.disabledReason != nil
        return Button { model.open(accountId: best.accountId) } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(off ? "\(model.accountLabel(best.accountId)) has the most room" : best.title)
                        .font(.system(size: 15, weight: .semibold))
                    Text(best.disabledReason ?? best.detail)
                        .font(.system(size: 11.5)).opacity(off ? 0.65 : 0.75)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                if !off { Image(systemName: "arrow.up.forward").font(.system(size: 13, weight: .semibold)) }
            }
            .foregroundStyle(off ? Tone.text : Tone.accentInk)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(off ? Tone.accentWash : Tone.accent))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(!off)
    }

    @ViewBuilder private func recent(preferred: String?) -> some View {
        let sessions = model.menuBarRecent
        if !sessions.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(preferred.map { "Continue in \(model.accountLabel($0))" } ?? "Recent conversations")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer(minLength: 8)
                    Button("All conversations") { model.selection = .sessions; showWindow() }
                        .buttonStyle(.quietSmall)
                }
                .padding(.horizontal, 4).padding(.top, 6)
                VStack(spacing: 0) {
                    ForEach(Array(sessions.enumerated()), id: \.element.id) { index, session in
                        MenuBarSessionRow(session: session) { model.resumeFromMenuBar(session, preferred: preferred) }
                        if index < sessions.count - 1 { Rectangle().fill(Tone.line).frame(height: 1).padding(.leading, 12) }
                    }
                }
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Tone.row))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Button { showWindow() } label: {
                HStack(spacing: 7) {
                    Image(systemName: "macwindow").font(.system(size: 12.5))
                    Text("Open \(Brand.productName)")
                }
                .font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 12).frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Tone.tile))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Spacer(minLength: 8)
            MenuBarIconButton(symbol: "arrow.clockwise", name: "Refresh now") { Task { await model.refreshForMenuBar(panelOpened: true) } }
            MenuBarIconButton(symbol: "gearshape", name: "Settings") { model.selection = .settings; showWindow() }
            MenuBarIconButton(symbol: "power", name: "Quit \(Brand.productName)") { NSApplication.shared.terminate(nil) }
        }
        .padding(.top, 4)
    }

    private func showWindow() {
        openWindow(id: "main")
        NSApplication.shared.activate()
    }
}

/// A square key with a symbol: quiet until the pointer is over it.
private struct MenuBarIconButton: View {
    let symbol: String
    let name: String
    let run: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: run) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(hovered ? Tone.text : Tone.soft)
                .frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(hovered ? Tone.capsuleHover : Tone.tile))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(name)
        .accessibilityLabel(name)
    }
}

private struct MenuBarAccountCard: View {
    let card: AppModel.PlanCard
    let tint: Color
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Avatar(account: card.account, size: 26)
                Text(card.account.label).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                if let plan = card.plan { Tag(plan) }
                if card.isOpen { StatusLabel("Open", mood: .green) }
                Spacer(minLength: 8)
                Button(card.action, action: open)
                    .buttonStyle(.lineSmall)
                    .disabled(card.disabledReason != nil)
                    .reason(card.disabledReason)
                    .accessibilityLabel("\(card.action) \(card.account.label)")
            }
            if let alert = card.alert {
                Text(alert).font(.system(size: 12, weight: .medium)).foregroundStyle(Tone.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(card.meters) { meter in
                VStack(spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(meter.label).font(.system(size: 12.5)).foregroundStyle(Tone.soft)
                        Spacer(minLength: 8)
                        Text(meter.note).font(.system(size: 11.5)).foregroundStyle(Tone.faint).lineLimit(1)
                        Text(meter.percent.map { "\($0)%" } ?? "")
                            .font(.system(size: 13, weight: .semibold).monospacedDigit())
                            .frame(minWidth: 36, alignment: .trailing)
                    }
                    PlanBar(percent: meter.percent, tint: tint)
                }
                .accessibilityElement(children: .combine)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(card.footnote).foregroundStyle(Tone.faint).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if card.waiting > 0 { Text("\(card.waiting) waiting").foregroundStyle(Tone.warn) }
            }
            .font(.system(size: 11))
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Tone.row))
    }
}

private struct MenuBarSessionRow: View {
    let session: WorkSession
    let resume: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: resume) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(session.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    HStack(spacing: 12) {
                        label(session.project.isEmpty ? "bubble.left" : "folder", session.project.isEmpty ? "No project" : session.project)
                        if !session.branch.isEmpty { label("arrow.triangle.branch", session.branch) }
                        label("clock", Words.ago(minutes: session.minutesAgo))
                    }
                    .lineLimit(1)
                }
                Spacer(minLength: 6)
                Image(systemName: "play.fill")
                    .font(.system(size: 9.5))
                    .foregroundStyle(hovered ? Tone.accentInk : Tone.faint)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(hovered ? Tone.accent : Tone.tile))
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(hovered ? Tone.rowHover : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help("Resume: \(session.title)")
    }

    private func label(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 10))
            Text(text)
        }
        .font(.system(size: 11.5)).foregroundStyle(Tone.faint)
    }
}
