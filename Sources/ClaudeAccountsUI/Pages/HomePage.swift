import SwiftUI
import ClaudeAccountsCore

/// Home: what needs you, who is open, and what you were doing.
struct HomePage: View {
    @Bindable var model: AppModel
    @State private var menu: PopMenuSpec?

    private var store: SessionStore { model.workspace.sessions }

    typealias Need = HomeNeeds.Item

    var body: some View {
        if model.accounts.isEmpty && model.loadState != .loading { welcome } else { content }
    }

    // MARK: Welcome

    private var welcome: some View {
        Page {
            PageHead("Home")
            VStack(spacing: 8) {
                AppIconImage(size: 72).padding(.bottom, 14)
                Text("Welcome. Add your first account.").font(.system(size: 22, weight: .bold))
                Text("Each account gets its own Claude app, its own Terminal command and its own conversations. This app keeps them all in one place, backed up and in step.")
                    .font(.system(size: 14)).foregroundStyle(Tone.soft).multilineTextAlignment(.center).frame(maxWidth: 440)
                Button { model.presentAddAccount() } label: {
                    HStack(spacing: 6) { Image(systemName: "plus"); Text("Add an account") }
                }
                .buttonStyle(.key).padding(.top, 14)
            }
            .frame(maxWidth: .infinity).padding(.top, 90)
        }
    }

    // MARK: Content

    private var content: some View {
        let open = model.summaries.filter(\.isOpen)
        let waiting = model.summaries.reduce(0) { $0 + $1.waitingCount }
        let needs = needsList()
        let head = headline(needs: needs, open: open, waiting: waiting)
        let sessions = store.sessions.sorted { $0.minutesAgo < $1.minutesAgo }
        return Page {
            PageHead(head.title, subtitle: head.detail, size: 34) {
                Button { menu = PopMenuSpec(anchor: "newsession", entries: model.newSessionEntries(), trailingEdge: true) } label: {
                    HStack(spacing: 6) { Image(systemName: "square.and.pencil"); Text("New session") }
                }
                .buttonStyle(.line).popAnchor("newsession")
                Button { model.presentAddAccount() } label: {
                    HStack(spacing: 6) { Image(systemName: "plus"); Text("Add an account") }
                }
                .buttonStyle(.capsule)
                .disabled(model.legacyImportPending)
            }
            if model.legacyImportPending { setupBanner.padding(.top, 22) }
            if let notes = model.reorganizing { ReorganizeBanner(app: model, notes: notes).padding(.top, 22) }
            HomeLedger(model: model).padding(.top, 40)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 56) {
                    mainColumn(sessions).frame(minWidth: 440, maxWidth: .infinity, alignment: .leading)
                    sideColumn(needs).frame(width: 340, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: 44) {
                    sideColumn(needs)
                    mainColumn(sessions)
                }
            }
            .padding(.top, 40)
            HomeAround(model: model).padding(.top, 56)
        }
        .popMenuHost($menu, model: model)
        .task { model.loadReorganizing() }
    }

    /// What the page is about, said once at the top: the thing that matters most right now.
    private func headline(needs: [Need], open: [AccountSummary], waiting: Int) -> (title: String, detail: String) {
        // "Everything is in step" is the headline itself, so the line under it does not say it again.
        var base = subtitle(open: open, waiting: waiting)
        if needs.isEmpty, waiting == 0 { base = base.replacingOccurrences(of: " Everything is in step.", with: "") }
        // Until the old setup is imported nothing can be changed, so nothing is called in step.
        if model.legacyImportPending {
            return ("Set up the app to finish.", base.replacingOccurrences(of: " Everything is in step.", with: ""))
        }
        let watch = model.workspace.watch
        let now = model.now()
        let out = model.accounts.compactMap { account in watch.outNow(account.id, now: now).map { (account, $0) } }
            .sorted { ($0.1.resetsAt ?? .distantFuture) < ($1.1.resetsAt ?? .distantFuture) }
        let rest = model.accounts.filter { account in watch.outNow(account.id, now: now) == nil && watch.sharedHit(account.id, now: now) == nil }.map(\.label)
        let room = rest.isEmpty ? "" : " " + rest.joined(separator: " or ") + " still has room."
        if let first = out.first {
            let names = out.map { $0.0.label }
            let who = names.count > 1 ? names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "") : (names.first ?? "")
            let lead = names.count > 1 && first.1.resetsAt != nil ? "\(first.0.label) is first. " : ""
            return ("\(who) \(names.count > 1 ? "are" : "is") out of usage.", lead + (first.1.resetsAt.map { LimitsReal.back($0, now: now) } ?? "") + room)
        }
        if let id = model.countedIds.first(where: { watch.sharedHit($0, now: now) != nil }), let hit = watch.sharedHit(id, now: now) {
            return ("\(model.limitLabel(id)) reached a limit.", (hit.resetsAt.map { LimitsReal.back($0, now: now) } ?? "") + room)
        }
        if !needs.isEmpty { return ("\(Words.plural(needs.count, "thing")) \(needs.count == 1 ? "needs" : "need") you.", base) }
        return ("Everything is in step.", base)
    }

    private func mainColumn(_ sessions: [WorkSession]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let first = sessions.first {
                HomeContinue(model: model, session: first)
                let rest = Array(sessions.dropFirst().prefix(7))
                if !rest.isEmpty {
                    let groups = Dictionary(grouping: rest) { Words.dayGroup(minutes: $0.minutesAgo) }
                    let order = rest.map { Words.dayGroup(minutes: $0.minutesAgo) }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
                    SectionHead("Earlier") { LinkButton("All \(store.sessions.count) sessions") { model.selection = .sessions } }.padding(.top, 36)
                    ForEach(order, id: \.self) { group in
                        DayHeading(title: group, count: groups[group]?.count ?? 0)
                        ForEach(Array((groups[group] ?? []).enumerated()), id: \.element.id) { index, session in
                            SessionRow(model: model, session: session, rule: index > 0, dayInHeading: true) { model.openSession(session.id) }
                        }
                    }
                }
            } else {
                SectionHead("Sessions") {}
                Text("Conversations you start with any account show up here.").font(.system(size: 13.5)).foregroundStyle(Tone.soft).padding(.top, 8)
            }
        }
    }

    private func sideColumn(_ needs: [Need]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HomeNeeds(items: needs)
            pinned.padding(.top, 34)
        }
    }

    @ViewBuilder
    private var pinned: some View {
        let pins = store.sessions.filter(\.pinned)
        if !pins.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                SectionHead("Pinned", count: "\(pins.count)") {}.padding(.bottom, 8)
                ForEach(pins) { session in PinnedLine(model: model, session: session) }
            }
        }
    }

    private func subtitle(open: [AccountSummary], waiting: Int) -> String {
        let accounts = Words.plural(model.accounts.count, "account")
        let state = open.isEmpty ? "none open" : open.map(\.label).joined(separator: " and ") + " open now"
        let tail = waiting > 0 ? "\(Words.plural(waiting, "conversation")) waiting to be brought in." : "Everything is in step."
        return "\(accounts), \(state). \(tail)"
    }

    private var setupBanner: some View {
        let names = model.summaries.map(\.label)
        let list = names.count > 1 ? names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "") : names.joined()
        let others = model.accounts.filter { !$0.isDefault }.map { "Claude – \($0.label)" }
        let problem = model.setupLocationProblem
        return Banner(
            symbol: "sparkles", title: "Set up \(Brand.productName)",
            text: problem.map { "First: \($0)" }
                ?? "It found \(Words.plural(names.count, "account")) on this Mac: \(list). "
                + (others.isEmpty ? "" : "Setting up rebuilds \(others.joined(separator: ", ")) in your Applications folder (the old one goes to the Trash). ")
                + "Conversations, sign ins and Terminal commands stay as they are.",
            mood: .accent
        ) {
            if problem == nil {
                Button("Set up") {
                    Task { await model.previewLegacyImport() }
                }
                .buttonStyle(.key).disabled(model.writeGate.owner != nil)
            } else {
                Button("Show the app in Finder") { model.revealApp() }.buttonStyle(.key)
            }
        }
    }

    // MARK: Needs you

    private func needsList() -> [Need] {
        var out: [Need] = []
        let now = model.now()
        for id in model.countedIds {
            guard let hit = model.workspace.watch.sharedHit(id, now: now) else { continue }
            out.append(Need(
                id: "shared-" + id, mood: .amber, symbol: "gauge.with.needle",
                title: "\(model.limitLabel(id)) reached a limit",
                detail: (hit.resetsAt.map { LimitsReal.back($0, now: now) } ?? "Claude did not say when it is back.")
                    + " They share conversations, so the logs do not say which one.",
                button: "See limits"
            ) { model.selection = .limits })
        }
        for account in model.accounts {
            guard let event = model.workspace.watch.outNow(account.id, now: now) else { continue }
            let other = model.accounts.filter { $0.id != account.id && model.workspace.watch.outNow($0.id, now: now) == nil && model.workspace.watch.sharedHit($0.id, now: now) == nil }
            let offer = model.continueOffer(from: account.id)
            out.append(Need(
                id: "out-" + account.id, mood: .red, symbol: "gauge.with.needle",
                title: "\(account.label) is out of usage",
                detail: (event.resetsAt.map { LimitsReal.back($0, now: now) } ?? "Claude did not say when it is back.")
                    + (other.isEmpty ? "" : " \(other.map(\.label).joined(separator: " or ")) still has room.")
                    + (offer.map { " Continue \"\($0.shortTitle)\" there." } ?? ""),
                button: offer?.button ?? "See limits"
            ) {
                if let offer { model.continueElsewhere(offer) } else { model.selection = .limits }
            })
        }
        for summary in model.summaries where summary.waitingCount > 0 {
            let waiting = summary.waitingCount
            let newer = summary.waiting.filter(\.isContinued).count
            let missing = waiting - newer
            let title: String
            if missing == 0 {
                title = "\(Words.plural(newer, "conversation")) in \(summary.label) \(newer == 1 ? "has" : "have") newer messages elsewhere"
            } else {
                title = "\(Words.plural(missing, "conversation")) \(missing == 1 ? "is" : "are") not in \(summary.label) yet"
                    + (newer > 0 ? ", \(newer) more with newer messages" : "")
            }
            out.append(Need(
                id: "bring-" + summary.id, mood: .amber, symbol: "arrow.left.arrow.right",
                title: title, detail: "Bringing them in backs up first and can be undone.", button: "Bring in"
            ) {
                model.presentRealBringIn(into: summary.id)
            })
        }
        let bad = model.workspace.safety.checks.filter { $0.status != .ok }
        if !bad.isEmpty {
            out.append(Need(
                id: "health", mood: .amber, symbol: "checkmark.shield",
                title: "\(Words.plural(bad.count, "check")) to look at", detail: bad.prefix(3).map(\.name).joined(separator: ", "), button: "Open Health"
            ) { model.selection = .health })
        }
        out.append(contentsOf: libraryNeeds())
        return out
    }

    private func libraryNeeds() -> [Need] {
        let lib = model.workspace.library
        var out: [Need] = []
        let updates = lib.plugins.filter { !$0.market && $0.hasUpdate && !$0.installedOn.isEmpty }
        if !updates.isEmpty {
            out.append(Need(
                id: "plugin-updates", mood: .plain, symbol: "arrow.down.circle",
                title: "\(Words.plural(updates.count, "plugin")) can be updated", detail: updates.map(\.name).joined(separator: ", "), button: "Review"
            ) { model.selection = .plugins })
        }
        return out
    }
}

/// A pinned conversation in the side column: a pin, its title and where it lives.
private struct PinnedLine: View {
    let model: AppModel
    let session: WorkSession
    @State private var hovering = false

    var body: some View {
        Button { model.openSession(session.id) } label: {
            HStack(spacing: 10) {
                Image(systemName: "pin.fill").font(.system(size: 10.5)).foregroundStyle(Tone.warn).frame(width: 14)
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.title).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Tone.text).lineLimit(1)
                    Text((session.project.isEmpty ? "No project" : session.project) + "  \u{00B7}  " + model.accountLabel(session.account))
                        .font(.system(size: 12.5)).foregroundStyle(Tone.faint).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: Metrics.rowRadius, style: .continuous).fill(hovering ? Tone.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// The Claude app icon at a size, for welcome screens.
struct AppIconImage: View {
    var size: CGFloat

    var body: some View {
        AppIconBadge(text: "", color: .clear, size: size, ring: .clear)
    }
}
