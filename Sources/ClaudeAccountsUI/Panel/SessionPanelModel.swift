import Foundation
import Observation
import ClaudeAccountsCore

/// A session being started from the panel: where and as whom. What it is to do is the model's `task`.
struct PanelComposer: Equatable {
    /// The folders to choose from; none when no session has been anywhere yet.
    var folders: [String]
    var folder = 0
    var account: String

    var chosenFolder: String? { folders.indices.contains(folder) ? folders[folder] : nil }
}

/// The open panel: what is typed, which row is chosen, the menus, and what the keys do.
@MainActor
@Observable
final class SessionPanelModel {
    enum Menu: Equatable { case actions, accounts }

    @ObservationIgnored let app: AppModel
    @ObservationIgnored var dismiss: () -> Void = {}
    /// Told when an action has run, so that what it says can be shown once the panel is gone.
    @ObservationIgnored var acted: () -> Void = {}
    @ObservationIgnored private let search: TalkSearch
    @ObservationIgnored private var searchTask: Task<Void, Never>?

    private(set) var panel = SessionPanel()
    private(set) var menu: Menu?
    private(set) var menuIndex = 0
    var menuQuery = "" { didSet { menuIndex = 0 } }
    /// Why the last key did nothing.
    var message: String?
    /// Command is held: rows show their numbers.
    var showsNumbers = false
    /// The keyboard is in the reply box.
    var replying = false
    /// What has been written for a session and not sent, kept while the panel is away.
    private(set) var drafts: [String: String] = [:]
    /// Why the last reply to a session did not go.
    private(set) var replyProblems: [String: String] = [:]
    /// Opens the panel again on a session, after a reply that could not go.
    @ObservationIgnored var reopen: (String) -> Void = { _ in }
    /// Says something once the panel is gone.
    @ObservationIgnored var announce: (String) -> Void = { _ in }
    /// The reply on its way. One at a time: two would write over each other in Claude's box.
    @ObservationIgnored private(set) var delivery: Task<Void, Never>?
    private var sending = false
    /// The keyboard is on the choices of the chosen session's question.
    private(set) var answering = false
    /// The choice Return would press.
    private(set) var answerIndex = 0
    /// Set while a new session is being written.
    private(set) var composer: PanelComposer?
    /// What that session is to do, kept while the panel is away.
    var task = ""
    /// Changes each time the panel opens, so the search field takes the keyboard again.
    private(set) var openings = 0
    /// The ends of older conversations that have been looked at.
    private(set) var looked: [String: LiveTranscript] = [:]
    /// The conversations that hold the words typed.
    private var inside: Set<String> = []
    /// Project names in the order their colours are handed out.
    private(set) var projects: [String] = []
    private var earlier: [PanelSession] = []
    /// The running ids `earlier` was read without.
    @ObservationIgnored private var excluded: Set<String> = []

    init(app: AppModel) {
        self.app = app
        search = app.talkSearch()
    }

    var query: String {
        get { panel.query }
        set { type(newValue) }
    }

    // MARK: Rows

    func opened() {
        searchTask?.cancel()
        panel = SessionPanel()
        panel.grouping = app.workspace.settings.panelByProject ? .project : .status
        inside = []
        menu = nil
        menuQuery = ""
        message = nil
        showsNumbers = false
        replying = false
        answering = false
        composer = nil
        openings += 1
        looked = [:]
        arrange()
        nameProjects()
        lookAtSelected()
    }

    private func nameProjects() {
        let listed = app.live.sessions.map(\.project) + recent.prefix(SessionPanel.recentRows).map(\.project)
        projects = Self.colourOrder(running: listed, others: earlier.map(\.project))
    }

    private func readEarlier() {
        excluded = Set(app.live.sessions.map(\.id))
        earlier = app.panelEarlier(running: excluded)
    }

    /// What runs, with the pins the conversation list holds.
    private var running: [PanelSession] {
        let pins = Set(app.workspace.sessions.sessions.filter(\.pinned).map(\.cliId))
        return app.live.sessions.map { session in
            var copy = session
            copy.pinned = pins.contains(session.id)
            return copy
        }
    }

    /// What can be listed as not running: nothing until it has been read what runs.
    private var recent: [PanelSession] { app.live.hasRead ? earlier : [] }

    /// Running projects first: colours are handed out in this order, and there are only so many that differ.
    nonisolated static func colourOrder(running: [String], others: [String]) -> [String] {
        let first = Set(running)
        return first.sorted() + Set(others).subtracting(first).sorted()
    }

    /// A newer reading of what runs. Rows keep their places.
    func refreshed() {
        let chosen = panel.selected
        // Something stopped or started, so what counts as not running has changed. Or the list had nothing yet: its
        // first read comes in two passes, and the quick one is enough to show.
        let arrived = earlier.isEmpty && !app.workspace.sessions.sessions.isEmpty
        if arrived || Set(app.live.sessions.map(\.id)) != excluded { readEarlier() }
        if panel.order.isEmpty {
            // Sessions that were not known when the panel opened still get a place.
            arrange()
            nameProjects()
        } else {
            panel.follow(running, earlier: recent)
        }
        for project in app.live.sessions.map(\.project) where !projects.contains(project) { projects.append(project) }
        // The session being written to may have ended or started asking. The keyboard never moves to another one.
        if replying, panel.selected != chosen || !takesReply { replying = false }
        if answering, panel.selected != chosen || !takesAnswer { answering = false }
        lookAtSelected()
    }

    /// The conversation list arrived or changed while the panel was already open.
    func listed() {
        readEarlier()
        // Already searching: what has just arrived is searched too.
        if query.isEmpty { panel.follow(running, earlier: recent) } else { arrange() }
        lookAtSelected()
        for project in earlier.map(\.project) where !projects.contains(project) { projects.append(project) }
        // A new session being written gets the folders that were not known yet, under the ones it has.
        if let folders = composer?.folders {
            let all = Self.projectFolders(preferred: nil, sessions: app.live.sessions + earlier) { app.folderExists($0) }
            composer?.folders = Array((folders + all.filter { !folders.contains($0) }).prefix(12))
        }
    }

    /// Chooses one conversation. One that ended too long ago to be listed is searched by its title.
    func reveal(_ id: String) {
        if panel.account != nil { choose(account: nil) }
        if !panel.order.contains(where: { $0.id == id }) {
            guard let title = session(id)?.title else { return }
            query = title
        }
        if panel.order.contains(where: { $0.id == id }) { select(id) }
    }

    func session(_ id: String) -> PanelSession? {
        running.first { $0.id == id } ?? earlier.first { $0.id == id }
    }

    var selected: PanelSession? { panel.selected.flatMap(session) }

    /// The words found inside a conversation, when that is why it is listed.
    func found(in id: String) -> TalkMatch? {
        guard TalkSearch.worth(query) == search.words else { return nil }
        let listed = app.workspace.sessions.sessions.first { $0.cliId == id }
        return listed.flatMap { search.hits[$0.id]?.shown.first }
    }

    private func arrange() {
        readEarlier()
        panel.arrange(running, earlier: query.isEmpty ? recent : earlier, found: inside)
    }

    /// Lists the sessions by what they need or by their project, and remembers which.
    func group(by grouping: PanelGrouping) {
        menu = nil
        message = nil
        app.workspace.settings.panelByProject = grouping == .project
        panel.grouping = grouping
        arrange()
        selectionChanged()
    }

    private func type(_ text: String) {
        guard text != panel.query else { return }
        menu = nil
        message = nil
        panel.query = text
        panel.selected = nil
        inside = []
        arrange()
        selectionChanged()
        searchTask?.cancel()
        guard !TalkSearch.worth(text).isEmpty else { return }
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard let self, !Task.isCancelled else { return }
            await searchInside(text)
        }
    }

    private func searchInside(_ text: String) async {
        await search.search(text, in: app.workspace.sessions.sessions)
        guard panel.query == text else { return }
        let ids = search.found(for: text)
        let cli = Set(app.workspace.sessions.sessions.filter { ids.contains($0.id) }.map(\.cliId))
        guard !cli.isEmpty else { return }
        inside = cli
        arrange()
        selectionChanged()
    }

    func select(_ id: String) {
        panel.selected = id
        message = nil
        selectionChanged()
    }

    private func selectionChanged() {
        replying = false
        answering = false
        lookAtSelected()
    }

    /// A conversation that is not running is read once it is chosen.
    private func lookAtSelected() {
        guard let session = selected, session.host == nil, looked[session.id] == nil else { return }
        looked[session.id] = LiveTranscript()
        Task { [weak self] in
            guard let self else { return }
            looked[session.id] = await app.live.transcript(of: session.id)
        }
    }

    // MARK: Replying

    var takesReply: Bool { selected.map(app.takesReply) ?? false }

    /// What is written for the chosen session.
    var draft: String {
        get { panel.selected.flatMap { drafts[$0] } ?? "" }
        set {
            guard let id = panel.selected, newValue != draft else { return }
            drafts[id] = newValue.isEmpty ? nil : newValue
            replyProblems[id] = nil
        }
    }

    var replyProblem: String? { panel.selected.flatMap { replyProblems[$0] } }

    /// Sends what is written to the chosen session. The panel goes away at once, and comes back only if nothing
    /// could be sent.
    func sendReply() {
        guard let session = selected, app.takesReply(session) else { return }
        let id = session.id
        let written = drafts[id]
        let text = (written ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard !sending else {
            message = "Still sending the last one."
            return
        }
        guard app.dependencies.claudeWindow.allowed() else {
            replyProblems[id] = "Allow \(Brand.productName) under System Settings, Privacy & Security, Accessibility, then press Return again."
            return
        }
        sending = true
        replyProblems[id] = nil
        replying = false
        dismiss()
        delivery = Task { [weak self] in
            guard let self else { return }
            let report = await app.sendReply(text, to: session)
            sending = false
            switch report {
            case .sent:
                // Anything written since is a new message.
                if drafts[id] == written { drafts[id] = nil }
            case .unconfirmed:
                announce("Could not confirm your reply to \(session.title) arrived. Check it before sending again.")
            case .failed(let why):
                replyProblems[id] = why
                reopen(id)
                // With no box to say it under, the line at the bottom says it.
                if panel.selected != id || !takesReply { message = why }
            }
        }
    }

    // MARK: Answering

    var takesAnswer: Bool { selected.map(app.takesAnswer) ?? false }

    /// Presses a choice of the chosen session's question. As with a reply, the panel goes away at once and comes back
    /// only if the question was not answered.
    func pick(_ index: Int) {
        guard let session = selected, app.takesAnswer(session), session.options.indices.contains(index) else { return }
        let id = session.id
        guard !sending else {
            message = "Still sending the last one."
            return
        }
        guard app.dependencies.claudeWindow.allowed() else {
            replyProblems[id] = "Allow \(Brand.productName) under System Settings, Privacy & Security, Accessibility, then choose again."
            return
        }
        sending = true
        replyProblems[id] = nil
        answering = false
        dismiss()
        delivery = Task { [weak self] in
            guard let self else { return }
            let report = await app.sendAnswer(index, to: session)
            sending = false
            switch report {
            case .sent:
                break
            case .unconfirmed:
                announce("Could not confirm your answer to \(session.title) arrived. Check it in Claude.")
            case .failed(let why):
                replyProblems[id] = why
                reopen(id)
                if panel.selected != id || !takesAnswer { message = why }
            }
        }
    }

    static let quickReplies = ["Continue", "Commit and push"]

    /// Sends one of the usual replies, when nothing is written that it would replace.
    func sendQuick(_ index: Int) {
        guard takesReply, draft.isEmpty, Self.quickReplies.indices.contains(index) else { return }
        draft = Self.quickReplies[index]
        sendReply()
    }

    // MARK: Actions and menus

    var items: [PanelActionItem] { selected.map { app.panelItems(for: $0) } ?? [] }

    /// The actions the menu's search field leaves.
    var choices: [PanelActionItem] {
        menuQuery.isEmpty ? items : items.filter { $0.label.localizedCaseInsensitiveContains(menuQuery) }
    }

    /// Nil stands for all accounts.
    var accountChoices: [String?] {
        let ids: [String?] = app.accounts.map(\.id)
        // A new session is in one account.
        return composer == nil ? [nil] + ids : ids
    }

    func toggle(_ wanted: Menu) {
        message = nil
        showsNumbers = false
        guard menu != wanted, wanted != .actions || selected != nil else {
            menu = nil
            return
        }
        menu = wanted
        answering = false
        menuQuery = ""
        menuIndex = wanted == .accounts ? accountChoices.firstIndex(of: composer?.account ?? panel.account) ?? 0 : 0
    }

    func closeMenu() { menu = nil }

    func choose(account: String?) {
        menu = nil
        if composer != nil {
            if let account { composer?.account = account }
            message = nil
            return
        }
        panel.account = account
        panel.selected = nil
        arrange()
        selectionChanged()
    }

    func run(_ action: PanelAction) {
        guard let session = selected, let item = app.panelItems(for: session).first(where: { $0.action == action }) else { return }
        menu = nil
        if let reason = item.blocked {
            message = reason
            return
        }
        if action == .newSession {
            compose()
            return
        }
        // Pinning changes the list, so the list stays.
        if action == .pin {
            app.panelPerform(action, on: session)
            arrange()
            return
        }
        dismiss()
        app.panelPerform(action, on: session)
        acted()
    }

    /// True when the key was the panel's, so it does not reach the text field.
    @discardableResult
    func handle(_ key: PanelKey) -> Bool {
        message = nil
        if composer != nil { return handleComposing(key) }
        switch key {
        case .up, .down:
            let step = key == .up ? -1 : 1
            switch menu {
            case .actions: menuIndex = max(0, min(choices.count - 1, menuIndex + step))
            case .accounts: menuIndex = max(0, min(accountChoices.count - 1, menuIndex + step))
            case nil:
                if answering {
                    answerIndex = max(0, min((selected?.options.count ?? 1) - 1, answerIndex + step))
                } else {
                    panel.move(step)
                    selectionChanged()
                }
            }
        case .run:
            switch menu {
            case .actions: if choices.indices.contains(menuIndex) { run(choices[menuIndex].action) }
            case .accounts: if accountChoices.indices.contains(menuIndex) { choose(account: accountChoices[menuIndex]) }
            case nil:
                if replying { sendReply() } else if answering { pick(answerIndex) } else { run(.open) }
            }
        case .reply:
            if replying || answering {
                replying = false
                answering = false
            } else if menu == nil, takesReply {
                replying = true
            } else if menu == nil, takesAnswer {
                answering = true
                answerIndex = 0
            }
        case .terminal: run(.other)
        case .continueElsewhere: run(.continueElsewhere)
        case .back:
            if replying {
                replying = false
            } else if answering {
                answering = false
            } else if menu != nil {
                menu = nil
            } else if !query.isEmpty {
                query = ""
            } else {
                dismiss()
            }
        case .group: group(by: panel.grouping == .project ? .status : .project)
        case .actions: toggle(.actions)
        case .accounts: toggle(.accounts)
        case .transcript: run(.transcript)
        case .newSession: compose()
        case .copy: run(.copy)
        case .pin: run(.pin)
        case .jump(let number):
            // In the reply box the numbers are the replies that need no typing.
            if replying {
                sendQuick(number - 1)
                return true
            }
            guard let id = panel.row(number) else { return true }
            panel.selected = id
            run(.open)
        }
        return true
    }

    // MARK: A new session

    /// Asks what the new session is to do, where and as whom.
    func compose() {
        menu = nil
        message = nil
        replying = false
        answering = false
        showsNumbers = false
        readEarlier()
        let folders = Self.projectFolders(preferred: selected?.folder, sessions: app.live.sessions + earlier) { app.folderExists($0) }
        composer = PanelComposer(folders: folders, account: app.panelNewAccount(filtered: panel.account))
    }

    func closeComposer() {
        composer = nil
        menu = nil
        message = nil
    }

    func chooseFolder(_ index: Int) {
        guard composer?.folders.indices.contains(index) == true else { return }
        composer?.folder = index
        message = nil
    }

    func start() {
        guard let composer else { return }
        if let reason = app.newSessionBlockedReason(composer.account) {
            message = reason
            return
        }
        let words = task.trimmingCharacters(in: .whitespacesAndNewlines)
        self.composer = nil
        task = ""
        dismiss()
        app.startTask(words, folder: composer.chosenFolder, account: composer.account)
        acted()
    }

    /// Where a session can start: the folder in hand, then those used lately.
    nonisolated static func projectFolders(preferred: String?, sessions: [PanelSession], exists: (String) -> Bool) -> [String] {
        let latest = sessions.sorted { $0.since > $1.since }.map(\.folder)
        var out: [String] = []
        for folder in ([preferred ?? ""] + latest).map(PanelText.root) where !folder.isEmpty && !out.contains(folder) {
            guard !folder.contains("/scratch-workspaces/"), exists(folder) else { continue }
            out.append(folder)
            if out.count == 12 { break }
        }
        return out
    }

    private func handleComposing(_ key: PanelKey) -> Bool {
        switch key {
        case .up, .down:
            let step = key == .up ? -1 : 1
            if menu == .accounts {
                menuIndex = max(0, min(accountChoices.count - 1, menuIndex + step))
            } else if let composer {
                chooseFolder(max(0, min(composer.folders.count - 1, composer.folder + step)))
            }
        case .run:
            if menu == .accounts {
                if accountChoices.indices.contains(menuIndex) { choose(account: accountChoices[menuIndex]) }
            } else {
                start()
            }
        case .back:
            if menu != nil { menu = nil } else { closeComposer() }
        case .accounts:
            toggle(.accounts)
        default:
            break
        }
        return true
    }
}
