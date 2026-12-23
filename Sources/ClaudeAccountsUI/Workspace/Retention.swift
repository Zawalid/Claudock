import ClaudeAccountsCore

/// The one row about how long Claude Code keeps conversations, worked out from what each account's settings say.
struct RetentionRow: Equatable {
    struct Choice: Equatable {
        var days: Int
        var title: String
    }

    /// Nil when the accounts differ or none has a value that can be told.
    var selected: Int?
    /// What the menu shows when nothing is selected.
    var prompt: String
    var choices: [Choice]
    var detail: String
}

enum RealRetention {
    /// A hundred years: Claude Code takes no value for "never delete", and 0 is refused.
    static let keepAll = 36500
    private static let offered = [Retention.standardDays, 90, 365, keepAll]
    private static let what = "Claude Code deletes Terminal conversations after this long, with their checkpoints and pasted images. "
        + "Conversations from the Claude app are already kept."

    static func title(_ days: Int) -> String {
        switch days {
        case 365: "1 year"
        case keepAll...: "Keep all"
        default: Words.plural(days, "day")
        }
    }

    static func build(_ accounts: [(label: String, retention: Retention)]) -> RetentionRow? {
        guard !accounts.isEmpty else { return nil }
        let told: [(label: String, days: Int)] = accounts.compactMap { account in
            account.retention.effectiveDays.map { (account.label, min($0, keepAll)) }
        }
        let bad = accounts.filter { $0.retention == .notValid }.map(\.label)
        let unreadable = accounts.filter { $0.retention == .unreadable }.map(\.label)
        let values = Set(told.map(\.days))
        let selected = values.count == 1 && bad.isEmpty ? values.first : nil

        var detail = what
        if values.count > 1 {
            detail += " Now: " + told.map { "\($0.label) \(title($0.days))" }.joined(separator: ", ") + "."
        }
        for label in bad { detail += " \(label) has a value Claude Code does not accept." }
        for label in unreadable { detail += " The settings.json of \(label) cannot be read, so it is left alone." }

        let choices = Set(offered).union(selected.map { [$0] } ?? []).sorted()
        return RetentionRow(
            selected: selected, prompt: values.count > 1 ? "Differs" : "Choose",
            choices: choices.map { .init(days: $0, title: title($0)) }, detail: detail
        )
    }
}
