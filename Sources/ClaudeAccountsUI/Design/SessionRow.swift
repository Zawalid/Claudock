import SwiftUI

/// One conversation in a list, on two lines. The first is what it was about and when; the second is where it was done
/// (project, how long, what it changed) and which accounts have it. No tile: the project is named in words.
struct SessionRow: View {
    let model: AppModel
    var session: WorkSession
    var selected = false
    /// Shown as "Not in X" when the list is about an account that lacks the conversation.
    var missingIn: String?
    /// A hairline along the top edge, for every row but the first of a group.
    var rule = false
    /// The line is left out while this row or its neighbour is hovered or chosen, as in the prototype.
    var ruleHidden = false
    /// Inside a "Today" or "Yesterday" heading the day is left out of the time: "22:37", not "Yesterday, 22:37".
    var dayInHeading = false
    var action: () -> Void
    /// Told when the pointer enters or leaves, so a list can hide the line of the next row too.
    var onHoverChange: ((Bool) -> Void)?

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(session.title)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(Tone.text)
                        .lineLimit(1)
                    if session.pinned {
                        Image(systemName: "pin.fill").font(.system(size: 10)).foregroundStyle(Tone.warn).accessibilityLabel("Pinned")
                    }
                    Spacer(minLength: 12)
                    if let by = session.newerBy { Tag("Newer in \(model.accountLabel(by))", mood: .amber) }
                    if let missingIn { Tag("Not in \(model.accountLabel(missingIn))") }
                    Text(whenText)
                        .font(.system(size: 12.5).monospacedDigit())
                        .foregroundStyle(Tone.faint)
                        .lineLimit(1)
                }
                HStack(spacing: 0) {
                    meta
                    Spacer(minLength: 12)
                    AccountDots(model: model, ids: session.holders, ring: selected ? Tone.chosen : Tone.shell)
                }
            }
            .padding(.vertical, 3)
            .rowSurface(selected: selected)
            .overlay(alignment: .top) {
                if rule && !ruleHidden && !hovering && !selected { RowRule() }
            }
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hovering = inside
            onHoverChange?(inside)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var whenText: String {
        let text = Words.ago(minutes: session.minutesAgo)
        guard dayInHeading, let comma = text.firstIndex(of: ","), text.hasPrefix("Today") || text.hasPrefix("Yesterday") else { return text }
        return String(text[text.index(comma, offsetBy: 2)...])
    }

    /// "Atlas  52 min  2 commits  6 files": the project in the soft ink, the rest fainter.
    private var meta: some View {
        HStack(spacing: 10) {
            HStack(spacing: 5) {
                Image(systemName: session.project.isEmpty ? "bubble.left" : "folder").font(.system(size: 10.5))
                Text(session.project.isEmpty ? "No project" : session.project).lineLimit(1)
            }
            .foregroundStyle(Tone.soft)
            if session.hasTranscript { Text(Words.duration(session.minutes)).foregroundStyle(Tone.faint) }
            if session.commits > 0 { Text(Words.plural(session.commits, "commit")).foregroundStyle(Tone.faint) }
            if session.files > 0 { Text(Words.plural(session.files, "file")).foregroundStyle(Tone.faint) }
        }
        .font(.system(size: 12.5))
        .lineLimit(1)
    }
}

/// The accounts that have a conversation: a small dot in each one's colour with the name when there is room for it.
struct AccountDots: View {
    let model: AppModel
    var ids: [String]
    /// The colour behind the row, so overlapping dots are cut apart by a ring of it.
    var ring: Color = Tone.shell
    var named = true

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: -3) {
                ForEach(ids, id: \.self) { id in
                    Circle().fill(model.tint(id)).frame(width: 8, height: 8)
                        .overlay(Circle().stroke(ring, lineWidth: ids.count > 1 ? 1.5 : 0))
                }
            }
            if named, !ids.isEmpty { Text(text).font(.system(size: 12.5)).foregroundStyle(Tone.soft).lineLimit(1) }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("In " + ids.map(model.accountLabel).joined(separator: ", "))
    }

    private var text: String {
        ids.count > 2 ? "\(ids.count) accounts" : ids.map(model.accountLabel).joined(separator: ", ")
    }
}
