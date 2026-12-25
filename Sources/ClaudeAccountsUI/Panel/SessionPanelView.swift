import SwiftUI
import ClaudeAccountsCore

/// The session panel: a search field, the sessions by project or by what they need, the chosen one in detail, and two
/// floating bars.
struct SessionPanelView: View {
    static let size = CGSize(width: 860, height: 600)
    static let radius: CGFloat = 26
    static let listWidth: CGFloat = 432

    let state: SessionPanelModel

    var body: some View {
        let now = state.app.now()
        let hues = state.panel.grouping == .project ? [:] : PanelInk.projects(state.projects)
        VStack(spacing: 0) {
            if let composer = state.composer {
                PanelComposerView(state: state, composer: composer, hues: PanelInk.projects(state.projects))
            } else {
                PanelSearchRow(state: state)
                HStack(spacing: 0) {
                    if state.panel.order.isEmpty {
                        empty
                    } else {
                        PanelList(state: state, hues: hues, now: now)
                        Rectangle().fill(PanelInk.hair).frame(width: 1)
                        if let session = state.selected {
                            PanelDetail(state: state, session: session, hues: hues, now: now)
                        } else {
                            Spacer()
                        }
                    }
                }
                .frame(height: Self.size.height - 62)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .overlay(alignment: .bottomLeading) { PanelAccountsBar(state: state).padding(9) }
        .overlay(alignment: .bottomTrailing) {
            if !state.panel.order.isEmpty || state.composer != nil { PanelActionBar(state: state).padding(9) }
        }
        .overlay(alignment: .bottom) { notice }
        .overlay { menus }
        .foregroundStyle(PanelInk.text)
        .background(PanelInk.glass)
        .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        .overlay {
            // Brighter along the top, where light would catch the edge.
            RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        stops: [
                            .init(color: PanelInk.rimTop, location: 0), .init(color: PanelInk.rimLow, location: 0.22),
                            .init(color: PanelInk.rimLow, location: 1),
                        ],
                        startPoint: .top, endPoint: .bottom
                    ),
                    lineWidth: 1
                )
                .allowsHitTesting(false)
        }
    }

    private var empty: some View {
        let reading = !state.app.live.hasRead || !state.app.sessionFiles.loaded
        let title = !state.query.isEmpty ? "No sessions found" : reading ? "Looking for your sessions" : "No sessions yet"
        let detail = !state.query.isEmpty ? "Try a project name, or words from the conversation."
            : reading ? "This takes a moment the first time." : "Start one in Claude or a terminal and it appears here."
        return VStack(spacing: 4) {
            Text(title).font(.system(size: 14, weight: .semibold))
            Text(detail).font(.system(size: 13)).foregroundStyle(PanelInk.dim)
        }
        .padding(.top, 150)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private var notice: some View {
        if let message = state.message {
            Text(message)
                .font(.system(size: 12.5, weight: .medium))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 15).padding(.vertical, 9)
                .background(Capsule().fill(PanelInk.menu))
                .overlay(Capsule().strokeBorder(PanelInk.cardLine, lineWidth: 1))
                .shadow(color: .black.opacity(0.28), radius: 12, y: 6)
                .frame(maxWidth: 560)
                .padding(.bottom, 56)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder private var menus: some View {
        if let menu = state.menu {
            ZStack(alignment: menu == .actions ? .bottomTrailing : .topTrailing) {
                Color.clear.contentShape(Rectangle()).onTapGesture { state.closeMenu() }
                switch menu {
                case .actions: PanelActionsMenu(state: state).padding(.trailing, 9).padding(.bottom, 54)
                case .accounts: PanelAccountsMenu(state: state).padding(.trailing, 14).padding(.top, 52)
                }
            }
        }
    }
}

// MARK: Search

private struct PanelSearchRow: View {
    let state: SessionPanelModel
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 13) {
            Image(nsImage: MenuBarSpark.image(atLimit: false))
                .renderingMode(.template)
                .resizable()
                .frame(width: 20, height: 20)
                .foregroundStyle(PanelInk.faint)
                .accessibilityHidden(true)
            TextField(
                "Search sessions", text: Binding(get: { state.query }, set: { state.query = $0 }),
                prompt: Text("Search sessions...").foregroundStyle(PanelInk.faint)
            )
            .textFieldStyle(.plain)
            .font(.system(size: 18))
            .tint(PanelInk.text)
            .focused($focused)
            grouping
            filter
        }
        .padding(.leading, 19).padding(.trailing, 14).padding(.top, 2)
        .frame(height: 62)
        // Also when a new session is left: what was searched is still there.
        .onAppear { takeBack() }
        .onChange(of: state.openings) { focused = true }
        .onChange(of: state.menu) { _, menu in
            guard menu != .actions else { return }
            takeBack()
        }
        .onChange(of: state.replying) { _, replying in
            guard !replying else { return }
            takeBack()
        }
    }

    private func takeBack() {
        focused = true
        // A field that takes the keyboard back selects its words; the next letter would replace them.
        Task {
            try? await Task.sleep(for: .milliseconds(30))
            (NSApp.keyWindow?.firstResponder as? NSTextView)?.moveToEndOfDocument(nil)
        }
    }

    private var grouping: some View {
        HStack(spacing: 0) {
            ForEach([PanelGrouping.status, .project], id: \.self) { choice in
                let on = state.panel.grouping == choice
                Button { state.group(by: choice) } label: {
                    Text(choice == .status ? "Status" : "Project")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(on ? PanelInk.text : PanelInk.dim)
                        .padding(.horizontal, 11)
                        .frame(height: 24)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(on ? PanelInk.sel : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(PanelInk.card))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(PanelInk.cardLine, lineWidth: 1))
        .help("Group by status or by project (⌘G)")
    }

    private var filter: some View {
        PanelAccountButton(state: state, account: state.panel.account.flatMap { state.app.account(id: $0) })
    }
}

/// The account in use, opening the list of accounts.
struct PanelAccountButton: View {
    let state: SessionPanelModel
    /// Nil for all accounts.
    let account: AccountCopy?

    var body: some View {
        Button { state.toggle(.accounts) } label: {
            HStack(spacing: 7) {
                if let account {
                    Circle().fill(AccountColor.resolve(for: account).color).frame(width: 6, height: 6)
                } else {
                    Image(systemName: "person.2").font(.system(size: 12, weight: .medium))
                }
                Text(account?.label ?? "All accounts").font(.system(size: 13, weight: .medium))
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(state.menu == .accounts ? PanelInk.text : PanelInk.dim)
            .padding(.leading, 10).padding(.trailing, 9)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(state.menu == .accounts ? PanelInk.sel : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: List

private struct PanelList: View {
    let state: SessionPanelModel
    let hues: [String: Color]
    let now: Date

    private struct Section: Identifiable {
        var heading: PanelHeading
        var ids: [String]
        var id: PanelHeading { heading }
    }

    private static let top = "top"

    private var sections: [Section] {
        var out: [Section] = []
        for entry in state.panel.order {
            if out.last?.heading == entry.heading {
                out[out.count - 1].ids.append(entry.id)
            } else {
                out.append(Section(heading: entry.heading, ids: [entry.id]))
            }
        }
        return out
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 0).id(Self.top)
                    ForEach(sections) { section in
                        // Not searched for, the ones that ended are only the last few, so they are not counted.
                        let recent = section.heading == .state(.earlier) && state.query.isEmpty
                        HStack(spacing: 7) {
                            Text(recent ? "Recent" : section.heading.title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(PanelInk.dim)
                            if !recent {
                                Text("\(section.ids.count)").font(.system(size: 11.5, weight: .medium)).monospacedDigit().foregroundStyle(PanelInk.faint)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, section.id == sections.first?.id ? 2 : 9)
                        .padding(.bottom, 4)
                        ForEach(section.ids, id: \.self) { id in
                            if let session = state.session(id) {
                                PanelRow(
                                    state: state, session: session, heading: section.heading, number: number(of: id), hues: hues, now: now
                                )
                                    .id(id)
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                // Built again for the other grouping: a lazy stack keeps a row that moves between sections as it was.
                .id(state.panel.grouping)
            }
            // Keeps the chosen row clear of the floating bar.
            .safeAreaPadding(.bottom, 58)
            .scrollIndicators(.never)
            .onChange(of: state.panel.selected) { _, selected in
                guard let selected else { return }
                // The first row brings its group's name back with it.
                proxy.scrollTo(selected == state.panel.order.first?.id ? Self.top : selected)
            }
        }
        .frame(width: SessionPanelView.listWidth)
        // The rows fade out under the floating bar.
        .mask(alignment: .bottom) {
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .black.opacity(0.12)], startPoint: .top, endPoint: .bottom).frame(height: 62)
            }
        }
    }

    private func number(of id: String) -> Int? {
        guard state.showsNumbers, let at = state.panel.order.firstIndex(where: { $0.id == id }), at < 9 else { return nil }
        return at + 1
    }
}

private struct PanelRow: View {
    let state: SessionPanelModel
    let session: PanelSession
    let heading: PanelHeading
    let number: Int?
    let hues: [String: Color]
    let now: Date
    @State private var hovered = false

    var body: some View {
        let selected = state.panel.selected == session.id
        Button {
            if selected { state.run(.open) } else { state.select(session.id) }
        } label: {
            HStack(spacing: 12) {
                PanelMark(state: session.state, progress: session.ring).frame(width: 20)
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(session.title).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                    if !onOneLine {
                        Text(line).font(.system(size: 12)).lineLimit(1).truncationMode(.tail)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                trailing
            }
            .padding(.leading, 9).padding(.trailing, 10)
            .frame(height: onOneLine ? 32 : 45)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(selected ? PanelInk.sel : hovered ? PanelInk.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(onOneLine ? session.line : "")
    }

    private var underProject: Bool {
        if case .project = heading { return true }
        return false
    }

    /// Under its project a row needs one line, unless typing may have found words to show in it.
    private var onOneLine: Bool { underProject && state.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// The project in its colour, unless the heading names it, then what the session is doing.
    private var line: AttributedString {
        var out = AttributedString()
        if !underProject {
            var project = AttributedString(session.project)
            project.font = .system(size: 12, weight: .semibold)
            project.foregroundColor = hues[session.project] ?? PanelInk.text
            out = project + AttributedString("\u{2002}")
        }
        if let match = state.found(in: session.id), !session.state.needsYou {
            var rest = AttributedString(match.before)
            rest.foregroundColor = PanelInk.dim
            var found = AttributedString(match.match)
            found.foregroundColor = PanelInk.text
            found.font = .system(size: 12, weight: .semibold)
            var after = AttributedString(match.after)
            after.foregroundColor = PanelInk.dim
            return out + rest + found + after
        }
        if !session.lead.isEmpty {
            var lead = AttributedString(session.lead + " ")
            lead.foregroundColor = PanelInk.orange
            lead.font = .system(size: 12, weight: .medium)
            out += lead
        }
        var rest = AttributedString(session.line)
        rest.foregroundColor = PanelInk.dim
        out += rest
        let words = state.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !words.isEmpty, !session.state.needsYou, let range = out.range(of: words, options: .caseInsensitive) {
            out[range].foregroundColor = PanelInk.text
            out[range].font = .system(size: 12, weight: .semibold)
        }
        return out
    }

    /// The step it is on, else how long it has been this way.
    private var aside: (text: String, urgent: Bool) {
        // Asked while the panel was open: the row stays where it is, so it says so here.
        if onOneLine, session.state.needsYou { return (session.state == .question ? "asks you" : "wants an OK", true) }
        return (session.progress ?? PanelText.age(session.since, now: now), false)
    }

    @ViewBuilder private var trailing: some View {
        if let number {
            PanelKeycaps(keys: ["⌘", "\(number)"])
        } else {
            HStack(spacing: 7) {
                Text(aside.text).font(.system(size: 12)).monospacedDigit()
                    .foregroundStyle(aside.urgent ? PanelInk.orange : PanelInk.faint)
                if let account = session.accountId.flatMap({ state.app.account(id: $0) }) {
                    Circle().fill(AccountColor.resolve(for: account).color).frame(width: 6, height: 6)
                        .accessibilityLabel(account.label)
                }
            }
            .frame(minWidth: 42, alignment: .trailing)
        }
    }
}

// MARK: Detail

private struct PanelDetail: View {
    let state: SessionPanelModel
    let session: PanelSession
    let hues: [String: Color]
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(session.title).font(.system(size: 16, weight: .semibold)).lineLimit(2)
            HStack(spacing: 7) {
                PanelMark(state: session.state, size: 13, progress: session.ring)
                HStack(spacing: 0) {
                    Text(status).lineLimit(1)
                    // A long activity gives way, not the step and the time.
                    Text(statusEnd).lineLimit(1).fixedSize()
                }
                .font(.system(size: 12.5, weight: session.state.needsYou ? .medium : .regular))
                .foregroundStyle(session.state.needsYou ? PanelInk.orange : PanelInk.dim)
            }
            .padding(.top, 5)
            preview
                .padding(.top, 2)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
            if state.app.takesReply(session) {
                facts
                PanelReplyBox(state: state)
            } else {
                information
            }
        }
        .padding(.horizontal, 20).padding(.top, 2).padding(.bottom, 60)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var status: String {
        switch session.state {
        case .permission: return "Wants your permission"
        case .question: return "Asks you a question"
        case .working: return session.line
        case .background: return "Waiting on a command"
        case .finished: return "Finished"
        case .idle: return "Idle"
        case .closed: return "Closed"
        }
    }

    private var statusEnd: String {
        let age = PanelText.age(session.since, now: now)
        switch session.state {
        case .permission, .question: return age == "now" ? "" : ", \(age)"
        case .working, .background:
            let step = session.stepNumber.map { ", step \($0) of \(session.steps.count)" } ?? ""
            return step + (age == "now" ? "" : ", for \(age)")
        case .finished: return age == "now" ? " just now" : " \(age) ago"
        case .idle: return age == "now" ? "" : " for \(age)"
        case .closed: return age == "now" ? "" : ", used \(age) ago"
        }
    }

    private var answerIn: String {
        if case .terminal = session.host { return "Answer in the terminal." }
        return "Answer in Claude."
    }

    /// As much as there is room for: what was said goes first, then what was asked.
    private var preview: some View {
        ViewThatFits(in: .vertical) {
            contents(asked: true, said: true)
            contents(asked: true, said: false)
            contents(asked: false, said: false)
        }
    }

    @ViewBuilder private func contents(asked: Bool, said: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            switch session.state {
            case .permission:
                if !session.command.isEmpty { commandCard(session.command, lines: 6) }
                hint(session.note.isEmpty ? answerIn : "\(sentence(session.note)) \(answerIn)")
                plan
                if asked { youAsked(session.asked) }
            case .question:
                let pressable = state.app.takesAnswer(session)
                if !session.question.isEmpty { textCard(session.question, lines: 5).padding(.top, 12) }
                ForEach(Array(session.options.prefix(4).enumerated()), id: \.offset) { index, option in
                    if pressable {
                        Button { state.pick(index) } label: { choice(option, number: index + 1, lit: state.answering && state.answerIndex == index) }
                            .buttonStyle(.plain)
                    } else {
                        choice(option, number: nil, lit: false)
                    }
                }
                if pressable {
                    hint(state.answering ? "Press its number, or Return for the marked one." : "Press Tab to answer, or click a choice.")
                    if let problem = state.replyProblem {
                        Text(problem).font(.system(size: 12)).foregroundStyle(PanelInk.orange)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 3).padding(.top, 6)
                    }
                } else {
                    hint(answerIn)
                }
                if asked { youAsked(session.asked) }
            case .working, .background:
                if asked { youAsked(session.asked) }
                if !session.command.isEmpty { commandCard(session.command, lines: 3) }
                if session.state == .background { hint("Claude carries on by itself when it finishes.") }
                plan
                if said { claudeSaid(session.reply, lines: 2) }
            case .finished, .idle:
                // Without an answer since, what was asked is not what this answers.
                if asked, !session.reply.isEmpty { youAsked(session.asked) }
                claudeSaid(session.said.isEmpty ? "Nothing has been said yet." : session.said, lines: session.edited.isEmpty ? 9 : 6)
                filesEdited(session.edited)
            case .closed:
                let looked = state.looked[session.id]
                if asked, let looked, !looked.reply.isEmpty { youAsked(looked.asked) }
                let edited = looked?.edited ?? []
                claudeSaid((looked?.said).flatMap { $0.isEmpty ? nil : $0 } ?? session.line, lines: edited.isEmpty ? 9 : 6)
                filesEdited(edited)
            }
        }
    }

    /// One choice of a question, with its number when it can be pressed from here.
    private func choice(_ words: String, number: Int?, lit: Bool) -> some View {
        HStack(spacing: 10) {
            Circle().strokeBorder(lit ? Tone.accent : PanelInk.faint, lineWidth: 1.3).frame(width: 12, height: 12)
            Text(words).font(.system(size: 12.5)).lineLimit(1)
            Spacer(minLength: 0)
            if let number, state.answering { PanelKeycaps(keys: ["\(number)"]) }
        }
        .padding(.horizontal, 13)
        .frame(minHeight: 34)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(PanelCard())
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Tone.accentLine, lineWidth: lit ? 1.5 : 0))
        .contentShape(Rectangle())
        .padding(.top, 6)
    }

    @ViewBuilder private func youAsked(_ text: String) -> some View {
        if !text.isEmpty {
            labelled("You asked") {
                // Your own words, as they are.
                Text(verbatim: PanelText.excerpt(text)).font(.system(size: 12.5)).lineSpacing(3).lineLimit(2)
                    .padding(.horizontal, 13).padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(PanelCard())
            }
        }
    }

    /// The latest first, and how many more there are.
    @ViewBuilder private func filesEdited(_ paths: [String]) -> some View {
        if !paths.isEmpty {
            labelled(paths.count == 1 ? "1 file edited" : "\(paths.count) files edited") {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(paths.reversed().prefix(4), id: \.self) { path in
                        Text(PanelText.fileName(path, in: session.folder)).lineLimit(1).truncationMode(.middle)
                    }
                    if paths.count > 4 { Text("and \(paths.count - 4) more").foregroundStyle(PanelInk.faint) }
                }
                .font(.system(size: 12, design: .monospaced))
                .padding(.horizontal, 2)
            }
        }
    }

    @ViewBuilder private func claudeSaid(_ text: String, lines: Int) -> some View {
        if !text.isEmpty {
            labelled("Claude said") { textCard(PanelText.excerpt(text), lines: lines) }
        }
    }

    private func labelled<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(PanelInk.dim)
            content()
        }
        .padding(.top, 12)
    }

    private func sentence(_ text: String) -> String {
        text.hasSuffix(".") || text.hasSuffix("?") || text.hasSuffix("!") ? text : text + "."
    }

    private func commandCard(_ command: String, lines: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("$").foregroundStyle(PanelInk.faint)
            Text(command).lineLimit(lines).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 12, design: .monospaced))
        .lineSpacing(3)
        .padding(.horizontal, 13).padding(.vertical, 11)
        .modifier(PanelCard())
        .padding(.top, 12)
    }

    @ViewBuilder private func textCard(_ text: String, lines: Int) -> some View {
        if !text.isEmpty {
            Text((try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text))
                .font(.system(size: 12.5))
                .lineSpacing(3)
                .lineLimit(lines)
                .padding(.horizontal, 13).padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(PanelCard())
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(PanelInk.dim).lineLimit(2).padding(.horizontal, 2).padding(.top, 8)
    }

    /// The steps around the one being worked on, so a long plan does not push the rest away.
    @ViewBuilder private var plan: some View {
        if !session.steps.isEmpty {
            let current = session.steps.firstIndex { $0.state == .current } ?? 0
            let first = max(0, min(current - 2, session.steps.count - 6))
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(session.steps.enumerated()).dropFirst(first).prefix(6), id: \.offset) { _, step in
                    HStack(spacing: 9) {
                        if step.state == .done {
                            Image(systemName: "checkmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(PanelInk.faint)
                                .frame(width: 14)
                        } else {
                            PanelMark(
                                state: step.state == .current && !session.state.needsYou ? session.state : .idle, size: 13,
                                progress: step.state == .current ? session.ring : nil
                            )
                            .frame(width: 14)
                        }
                        Text(step.text)
                            .font(.system(size: 12.5, weight: step.state == .current ? .semibold : .regular))
                            .foregroundStyle(step.state == .done ? PanelInk.faint : PanelInk.text)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 2).padding(.top, 14)
        }
    }

    private var information: some View {
        let account = session.accountId.flatMap { state.app.account(id: $0) }
        let room = session.accountId.flatMap { id in state.app.planCards.first { $0.id == id }?.room }
        return VStack(alignment: .leading, spacing: 0) {
            if let context = session.context {
                row("Context") {
                    if let share = context.share {
                        Capsule().fill(PanelInk.cap).frame(width: 64, height: 4)
                            .overlay(alignment: .leading) {
                                Capsule().fill(share >= 0.9 ? PanelInk.orange : PanelInk.text).frame(width: max(4, 64 * share))
                            }
                            .accessibilityHidden(true)
                    }
                    Text(context.words).monospacedDigit()
                }
            }
            // Under a project heading the list has already said which.
            if state.panel.grouping == .status {
                row("Project") {
                    Text(session.project).fontWeight(.semibold).foregroundStyle(hues[session.project] ?? PanelInk.text)
                }
            }
            if !session.branch.isEmpty, session.branch != "HEAD" {
                row("Branch") { Text(session.branch).truncationMode(.middle) }
            }
            if let account {
                row("Account") {
                    Circle().fill(AccountColor.resolve(for: account).color).frame(width: 6, height: 6)
                    Text(account.label)
                    if let room, room <= 10 { Text("\(100 - room)% used").foregroundStyle(PanelInk.orange) }
                }
            }
        }
        .padding(.top, 14)
    }

    /// The same, on one line, so there is room for the reply box under it.
    private var facts: some View {
        let account = session.accountId.flatMap { state.app.account(id: $0) }
        let room = session.accountId.flatMap { id in state.app.planCards.first { $0.id == id }?.room }
        return VStack(spacing: 0) {
            Rectangle().fill(PanelInk.hair).frame(height: 1)
            HStack(spacing: 7) {
                if let context = session.context {
                    if let share = context.share {
                        Capsule().fill(PanelInk.cap).frame(width: 44, height: 4)
                            .overlay(alignment: .leading) {
                                Capsule().fill(share >= 0.9 ? PanelInk.orange : PanelInk.text).frame(width: max(4, 44 * share))
                            }
                            .accessibilityHidden(true)
                    }
                    Text(context.words).monospacedDigit()
                }
                Spacer(minLength: 8)
                // Under a project heading the list has already said which.
                if state.panel.grouping == .status {
                    Text(session.project).fontWeight(.semibold).foregroundStyle(hues[session.project] ?? PanelInk.text)
                }
                if !session.branch.isEmpty, session.branch != "HEAD" { Text(session.branch).truncationMode(.middle) }
                Spacer(minLength: 8)
                if let account {
                    Circle().fill(AccountColor.resolve(for: account).color).frame(width: 6, height: 6)
                    Text(account.label)
                    if let room, room <= 10 { Text("\(100 - room)% used").foregroundStyle(PanelInk.orange) }
                }
            }
            .font(.system(size: 12.5))
            .foregroundStyle(PanelInk.dim)
            .lineLimit(1)
            .frame(height: 30)
        }
        .padding(.top, 10)
    }

    private func row<Content: View>(_ name: String, @ViewBuilder value: () -> Content) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(PanelInk.hair).frame(height: 1)
            HStack(spacing: 12) {
                Text(name).foregroundStyle(PanelInk.dim)
                Spacer(minLength: 0)
                HStack(spacing: 7) { value() }.lineLimit(1)
            }
            .font(.system(size: 12.5))
            .frame(height: 27)
        }
    }
}

/// Where a reply is written. Tab brings the keyboard here and Return sends it.
private struct PanelReplyBox: View {
    let state: SessionPanelModel
    @FocusState private var focused: Bool
    @State private var cursor: TextSelection?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField("", text: Binding(get: { state.draft }, set: { state.draft = $0 }), selection: $cursor, axis: .vertical)
                    .textFieldStyle(.plain)
                    .accessibilityLabel("Reply to this session")
                    // Drawn here: a field that grows downwards shows its own hint as bright as real words.
                    .overlay(alignment: .leading) {
                        if state.draft.isEmpty {
                            Text("Reply to this session").foregroundStyle(PanelInk.faint).allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    .font(.system(size: 13))
                    .lineLimit(1...5)
                    .tint(Tone.accent)
                    .focused($focused)
                if !state.replying, state.draft.isEmpty { PanelKeycaps(keys: ["⇥"]) }
            }
            .padding(.leading, 12).padding(.trailing, 7).padding(.vertical, 9)
            .frame(minHeight: 38)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(PanelInk.card))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(state.replying ? Tone.accentLine : PanelInk.cardLine, lineWidth: state.replying ? 1.5 : 1)
            )
            .contentShape(Rectangle())
            .onTapGesture { focused = true }
            if state.replying, state.draft.isEmpty {
                HStack(spacing: 6) {
                    ForEach(Array(SessionPanelModel.quickReplies.enumerated()), id: \.offset) { index, words in
                        Button { state.sendQuick(index) } label: {
                            HStack(spacing: 7) {
                                Text(words).font(.system(size: 12, weight: .medium)).foregroundStyle(PanelInk.dim)
                                PanelKeycaps(keys: ["⌘", "\(index + 1)"])
                            }
                            .padding(.leading, 9).padding(.trailing, 5)
                            .frame(height: 26)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(PanelInk.card))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(PanelInk.cardLine, lineWidth: 1))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if let problem = state.replyProblem {
                Text(problem)
                    .font(.system(size: 12))
                    .foregroundStyle(PanelInk.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 8)
        .onAppear { focused = state.replying }
        // It only ever claims the keyboard. Leaving is the search field taking it back; dropping it here as well
        // could land after that and leave the keyboard nowhere.
        .onChange(of: state.replying) { _, replying in if replying { focused = true } }
        .onChange(of: focused) { _, focused in
            state.replying = focused
            // A field that takes the keyboard selects its words, and the next letter would replace them.
            if focused { cursor = TextSelection(insertionPoint: state.draft.endIndex) }
        }
    }
}

private struct PanelCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(PanelInk.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(PanelInk.cardLine, lineWidth: 1))
    }
}

// MARK: Floating bars

private struct PanelFloating: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(height: 38)
            .background(Capsule().fill(PanelInk.float).shadow(color: .black.opacity(0.18), radius: 9, y: 4))
            .overlay(Capsule().strokeBorder(PanelInk.cardLine, lineWidth: 1))
    }
}

/// Where each account's 5 hours stand.
private struct PanelAccountsBar: View {
    let state: SessionPanelModel

    var body: some View {
        let cards = state.app.planCards.prefix(3)
        if !cards.isEmpty {
            HStack(spacing: 16) {
                ForEach(cards) { card in
                    HStack(spacing: 7) {
                        Circle().fill(AccountColor.resolve(for: card.account).color).frame(width: 6, height: 6)
                        Text(card.account.label).foregroundStyle(PanelInk.dim).lineLimit(1)
                        if let used = card.meters.first?.percent {
                            Text("\(used)%").fontWeight(.semibold).foregroundStyle(used >= 90 ? PanelInk.orange : PanelInk.text)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .font(.system(size: 12.5, weight: .medium))
            .monospacedDigit()
            .padding(.horizontal, 16)
            .modifier(PanelFloating())
            .frame(maxWidth: 470, alignment: .leading)
        }
    }
}

private struct PanelActionBar: View {
    let state: SessionPanelModel

    var body: some View {
        HStack(spacing: 2) {
            if state.composer != nil {
                button("Start", keys: ["↵"], strong: true, lit: false) { state.start() }
                button("Back to the list", keys: ["esc"], strong: false, lit: false) { state.closeComposer() }
            } else if state.answering {
                button("Answer", keys: ["↵"], strong: true, lit: false) { state.pick(state.answerIndex) }
                button("Back to the list", keys: ["esc"], strong: false, lit: false) { _ = state.handle(.back) }
            } else if state.replying {
                button("Send", keys: ["↵"], strong: true, lit: false) { state.sendReply() }
                    .opacity(state.draft.isEmpty ? 0.5 : 1)
                button("Back to the list", keys: ["esc"], strong: false, lit: false) { state.replying = false }
            } else {
                if let primary = state.items.first {
                    button(primary.label, keys: ["↵"], strong: true, lit: false) { state.run(.open) }
                        .opacity(primary.blocked == nil ? 1 : 0.5)
                }
                button("Actions", keys: ["⌘", "K"], strong: false, lit: state.menu == .actions) { state.toggle(.actions) }
            }
        }
        .padding(.horizontal, 5)
        .modifier(PanelFloating())
    }

    private func button(_ title: String, keys: [String], strong: Bool, lit: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(title).font(.system(size: 13, weight: strong ? .semibold : .medium))
                    .foregroundStyle(strong || lit ? PanelInk.text : PanelInk.dim)
                PanelKeycaps(keys: keys)
            }
            .padding(.leading, 12).padding(.trailing, 7)
            .frame(height: 30)
            .background(Capsule().fill(lit ? PanelInk.sel : .clear))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: Menus

private struct PanelMenuSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(PanelInk.menu))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PanelInk.cardLine, lineWidth: 1))
            .shadow(color: .black.opacity(0.38), radius: 24, y: 12)
    }
}

private struct PanelMenuItem<Leading: View, Trailing: View>: View {
    var title: String
    var chosen: Bool
    var dimmed = false
    var action: () -> Void
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                leading.foregroundStyle(PanelInk.dim).frame(width: 16)
                Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Spacer(minLength: 8)
                trailing
            }
            .opacity(dimmed ? 0.45 : 1)
            .padding(.leading, 10).padding(.trailing, 8)
            .frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(chosen ? PanelInk.sel : hovered ? PanelInk.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

private struct PanelActionsMenu: View {
    let state: SessionPanelModel
    @FocusState private var focused: Bool

    var body: some View {
        let choices = state.choices
        VStack(alignment: .leading, spacing: 0) {
            Text(state.selected?.title ?? "")
                .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(PanelInk.dim).lineLimit(1)
                .padding(.horizontal, 10).padding(.top, 7).padding(.bottom, 5)
            ForEach(Array(choices.enumerated()), id: \.element.id) { index, item in
                // A rule between going there and starting something new.
                if item.action == .continueElsewhere, state.menuQuery.isEmpty {
                    Rectangle().fill(PanelInk.hair).frame(height: 1).padding(.horizontal, 8).padding(.vertical, 5)
                }
                PanelMenuItem(title: item.label, chosen: index == state.menuIndex, dimmed: item.blocked != nil) {
                    state.run(item.action)
                } leading: {
                    Image(systemName: item.symbol).font(.system(size: 13))
                } trailing: {
                    PanelKeycaps(keys: item.keys)
                }
                .help(item.blocked ?? "")
            }
            if choices.isEmpty {
                Text("No actions match").font(.system(size: 12.5)).foregroundStyle(PanelInk.dim).padding(.horizontal, 10).padding(.vertical, 8)
            }
            Rectangle().fill(PanelInk.hair).frame(height: 1).padding(.top, 5)
            TextField(
                "Search for actions", text: Binding(get: { state.menuQuery }, set: { state.menuQuery = $0 }),
                prompt: Text("Search for actions...").foregroundStyle(PanelInk.faint)
            )
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .tint(PanelInk.text)
            .focused($focused)
            .padding(.horizontal, 10).padding(.top, 9).padding(.bottom, 3)
        }
        .frame(width: 310)
        .modifier(PanelMenuSurface())
        .onAppear { focused = true }
    }
}

private struct PanelAccountsMenu: View {
    let state: SessionPanelModel

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(state.accountChoices.enumerated()), id: \.offset) { index, id in
                let account = id.flatMap { state.app.account(id: $0) }
                PanelMenuItem(title: account?.label ?? "All accounts", chosen: index == state.menuIndex) {
                    state.choose(account: id)
                } leading: {
                    if let account {
                        Circle().fill(AccountColor.resolve(for: account).color).frame(width: 6, height: 6)
                    } else {
                        Image(systemName: "person.2").font(.system(size: 12))
                    }
                } trailing: {
                    if id == state.composer?.account ?? state.panel.account { Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)) }
                }
            }
        }
        .frame(width: 188)
        .modifier(PanelMenuSurface())
    }
}
