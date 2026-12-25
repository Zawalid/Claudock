import SwiftUI
import ClaudeAccountsCore

/// Limits: how full each account's 5 hour and weekly windows are, as its own Claude app last read it, what each account
/// spent lately (counted from the logs), and every time Claude told an account it had reached a limit.
struct LimitsReal: View {
    let model: AppModel

    private var watch: WatchStore { model.workspace.watch }
    private var ids: [String] { model.accounts.map(\.id) }

    var body: some View {
        let now = model.now()
        // Who is out, the one back first at the top.
        let out = ids.compactMap { id in watch.outNow(id, now: now).map { (id, $0) } }
            .sorted { ($0.1.resetsAt ?? .distantFuture) < ($1.1.resetsAt ?? .distantFuture) }
        VStack(alignment: .leading, spacing: 0) {
            PageHead("Limits", subtitle: subtitle(out: out, now: now))
            ForEach(model.countedTogetherNotes, id: \.self) { note in
                Text(note + " A limit message in them does not say which account got it.")
                    .font(.system(size: 12.5)).foregroundStyle(Tone.faint).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
            }
            rightNow(now: now).padding(.top, 30)
            LimitBreakdownSection(model: model).padding(.top, 40)
            history(now: now).padding(.top, 40)
            WatchFootnote(text: "Percentages are what each account's Claude app last read and saved on this Mac, so they are as new as the last time that app was open. Reset times are worked out from that history and are approximate, unless a limit message gave the exact time. Tokens are counted from the conversation logs: they miss anything done on claude.ai or on another computer.")
                .padding(.top, 36)
        }
    }

    private func subtitle(out: [(String, LimitEvent)], now: Date) -> String {
        if let first = out.first {
            let names = out.map { model.accountLabel($0.0) }
            let who = names.count > 1 ? names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "") : (names.first ?? "")
            let head = "\(who) \(names.count > 1 ? "are" : "is") out of usage."
            guard let back = first.1.resetsAt else { return head }
            return head + (names.count > 1 ? " \(model.accountLabel(first.0)) is first. " : " ") + Self.back(back, now: now)
        }
        if let id = model.countedIds.first(where: { watch.sharedHit($0, now: now) != nil }), let hit = watch.sharedHit(id, now: now) {
            return "\(model.limitLabel(id)) reached a limit." + (hit.resetsAt.map { " " + Self.back($0, now: now) } ?? "")
        }
        if let best = model.planBest(model.planCards) { return best.sentence }
        return watch.limitEvents.isEmpty ? "No account has been told it reached a limit in the last 90 days." : "No account is out of usage right now."
    }

    /// "Back at 18:00, in 2 h 10 min".
    static func back(_ date: Date, now: Date) -> String {
        let minutes = max(0, Int(date.timeIntervalSince(now) / 60))
        let calendar = Calendar.current
        let clock = date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(Locale(identifier: "en_GB")))
        let day = calendar.isDate(date, inSameDayAs: now) ? "" : WatchDates.short(date) + ", "
        return "Back at \(day)\(clock), in \(Words.until(minutes))."
    }

    // MARK: Right now

    private func rightNow(now: Date) -> some View {
        let cards = model.planCards
        return WatchWidth { width in
            // The meters give up some width in a small window, so the account's own lines do not stack up.
            let meterWidth: CGFloat = width < 720 ? 160 : 190
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 20) {
                    WatchColumnTitle("Account")
                    WatchColumnTitle("5 hours").frame(width: meterWidth, alignment: .leading)
                    WatchColumnTitle("Week").frame(width: meterWidth, alignment: .leading)
                    WatchColumnTitle("Last 7 days", trailing: true).frame(width: 90)
                }
                .padding(.bottom, 8)
                ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
                    let week = watch.usageDays.filter { $0.daysAgo < 7 }.reduce(0) { $0 + ($1.tokensK[card.id] ?? 0) }
                    HStack(alignment: .top, spacing: 20) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 9) {
                                AccountDot(color: model.tint(card.id), size: 9)
                                Text(card.account.label).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                                if let plan = card.plan { Tag(plan) }
                            }
                            if let alert = card.alert {
                                Text(alert).font(.system(size: 12.5)).foregroundStyle(Tone.danger).fixedSize(horizontal: false, vertical: true)
                            } else if let hit = watch.opusOut(card.id, now: now) {
                                Text("Opus limit reached. " + (hit.resetsAt.map { Self.back($0, now: now) } ?? "")).font(.system(size: 12.5)).foregroundStyle(Tone.warn)
                            }
                            if let offer = model.continueOffer(from: card.id) {
                                LinkButton(offer.button) { model.continueElsewhere(offer) }
                                    .help("Resume \"\(offer.shortTitle)\" in \(offer.target.label)")
                                    .padding(.vertical, 2)
                            }
                            Text(card.footnote).font(.system(size: 12)).foregroundStyle(Tone.faint).fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        meter(card.meters.first, tint: model.tint(card.id)).frame(width: meterWidth, alignment: .leading)
                        VStack(alignment: .leading, spacing: 4) {
                            meter(card.meters.count > 1 ? card.meters[1] : nil, tint: model.tint(card.id))
                            if card.meters.count > 2, let opus = card.meters[2].percent {
                                Text("Opus week \(opus)%").font(.system(size: 11.5)).foregroundStyle(Tone.faint)
                            }
                        }
                        .frame(width: meterWidth, alignment: .leading)
                        tokens(card.id, week: week)
                    }
                    .padding(.vertical, 14)
                    .overlay(alignment: .top) { if index > 0 { Rectangle().fill(Tone.line).frame(height: 1) } }
                }
            }
        }
    }

    private func meter(_ meter: AppModel.PlanMeter?, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(meter?.percent.map { "\($0)%" } ?? "No reading")
                    .font(.system(size: 15, weight: .semibold).monospacedDigit())
                    .foregroundStyle(meter?.percent == nil ? Tone.faint : Tone.text)
                if let note = meter?.note, meter?.percent != nil || meter?.last != nil, !note.isEmpty {
                    Text(note).font(.system(size: 12)).foregroundStyle(Tone.faint).lineLimit(1)
                }
            }
            PlanBar(percent: meter?.percent, tint: tint)
        }
    }

    @ViewBuilder
    private func tokens(_ id: String, week: Int) -> some View {
        if watch.isCounted(id) {
            Text(week > 0 ? Words.tokens(k: week) : "None").foregroundStyle(week > 0 ? Tone.text : Tone.faint)
                .font(.system(size: 13.5).monospacedDigit()).frame(width: 90, alignment: .trailing)
        } else {
            Text("With \(model.accountLabel(watch.group(of: id)[0]))").foregroundStyle(Tone.faint)
                .font(.system(size: 12.5)).frame(width: 90, alignment: .trailing)
        }
    }

    static func name(_ kind: LimitKind?) -> String { kind?.hitName ?? "Usage limit" }

    // MARK: History

    private func history(now: Date) -> some View {
        let events = Array(watch.limitEvents.prefix(20))
        return VStack(alignment: .leading, spacing: 0) {
            SectionHead("Each time a limit was reached", count: events.isEmpty ? nil : "\(watch.limitEvents.count)").padding(.bottom, 8)
            if events.isEmpty {
                Text("No limit message found in the logs of the last 90 days.").font(.system(size: 13.5)).foregroundStyle(Tone.soft).padding(.vertical, 12)
            } else {
                ForEach(Array(events.enumerated()), id: \.element.id) { index, event in
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        Text(WatchDates.short(event.hitAt) + ", " + event.hitAt.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(Locale(identifier: "en_GB"))))
                            .font(.system(size: 13.5).monospacedDigit()).foregroundStyle(Tone.soft).frame(width: 150, alignment: .leading)
                        HStack(spacing: 8) {
                            AccountDot(color: model.tint(event.account), size: 8)
                            Text(model.limitLabel(event.account)).lineLimit(1)
                        }
                        .font(.system(size: 13.5)).frame(width: 170, alignment: .leading)
                        Text(Self.name(event.kind)).font(.system(size: 13.5, weight: .medium))
                        Spacer(minLength: 8)
                        if let back = event.resetsAt {
                            Text("back " + back.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(Locale(identifier: "en_GB"))))
                                .font(.system(size: 13)).foregroundStyle(Tone.faint)
                        }
                    }
                    .padding(.vertical, 11)
                    .overlay(alignment: .top) { if index > 0 { Rectangle().fill(Tone.line).frame(height: 1) } }
                }
            }
        }
    }
}
