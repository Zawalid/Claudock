import Foundation
import Observation
import ClaudeAccountsCore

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
    /// Changes each time the panel opens, so the search field takes the keyboard again.
    private(set) var openings = 0
    /// The ends of older conversations that have been looked at.
    private(set) var looked: [String: LiveTranscript] = [:]
    /// The conversations that hold the words typed.
    private var inside: Set<String> = []
    /// Project names in the order their colours are handed out.
    private(set) var projects: [String] = []
    private var earlier: [PanelSession] = []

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
        openings += 1
        looked = [:]
        arrange()
        nameProjects()
    }

    private func nameProjects() {
        projects = Self.colourOrder(running: app.live.sessions.map(\.project), others: earlier.map(\.project))
    }

    /// Running projects first: colours are handed out in this order, and there are only so many that differ.
    nonisolated static func colourOrder(running: [String], others: [String]) -> [String] {
        let first = Set(running)
        return first.sorted() + Set(others).subtracting(first).sorted()
    }

    /// A newer reading of what runs. Rows keep their places.
    func refreshed() {
        let count = panel.order.count
        panel.follow(app.live.sessions)
        // Sessions that were not known when the panel opened still get a place.
        if count == 0, !panel.order.isEmpty {
            arrange()
            nameProjects()
        }
        for project in app.live.sessions.map(\.project) where !projects.contains(project) { projects.append(project) }
    }

    /// The conversation list arrived or changed while the panel was already open.
    func listed() {
        earlier = app.panelEarlier(running: Set(app.live.sessions.map(\.id)))
        // Already searching: what has just arrived is searched too.
        if !query.isEmpty { arrange() }
        for project in earlier.map(\.project) where !projects.contains(project) { projects.append(project) }
    }

    /// Chooses one conversation. One that has ended is only listed when searched for, so it is searched by its title.
    func reveal(_ id: String) {
        if panel.account != nil { choose(account: nil) }
        if !panel.order.contains(where: { $0.id == id }) {
            guard let title = session(id)?.title else { return }
            query = title
        }
        if panel.order.contains(where: { $0.id == id }) { select(id) }
    }

    func session(_ id: String) -> PanelSession? {
        app.live.sessions.first { $0.id == id } ?? earlier.first { $0.id == id }
    }

    var selected: PanelSession? { panel.selected.flatMap(session) }

    /// The words found inside a conversation, when that is why it is listed.
    func found(in id: String) -> TalkMatch? {
        guard TalkSearch.worth(query) == search.words else { return nil }
        let listed = app.workspace.sessions.sessions.first { $0.cliId == id }
        return listed.flatMap { search.hits[$0.id]?.shown.first }
    }

    private func arrange() {
        earlier = app.panelEarlier(running: Set(app.live.sessions.map(\.id)))
        panel.arrange(app.live.sessions, earlier: earlier, found: inside)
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
        guard let session = selected, session.host == nil, looked[session.id] == nil else { return }
        looked[session.id] = LiveTranscript()
        Task { [weak self] in
            guard let self else { return }
            looked[session.id] = await app.live.transcript(of: session.id)
        }
    }

    // MARK: Actions and menus

    var items: [PanelActionItem] { selected.map { app.panelItems(for: $0) } ?? [] }

    /// The actions the menu's search field leaves.
    var choices: [PanelActionItem] {
        menuQuery.isEmpty ? items : items.filter { $0.label.localizedCaseInsensitiveContains(menuQuery) }
    }

    /// Nil stands for all accounts.
    var accountChoices: [String?] { [nil] + app.accounts.map(\.id) }

    func toggle(_ wanted: Menu) {
        message = nil
        showsNumbers = false
        guard menu != wanted, wanted != .actions || selected != nil else {
            menu = nil
            return
        }
        menu = wanted
        menuQuery = ""
        menuIndex = wanted == .accounts ? accountChoices.firstIndex(of: panel.account) ?? 0 : 0
    }

    func closeMenu() { menu = nil }

    func choose(account: String?) {
        menu = nil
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
        dismiss()
        app.panelPerform(action, on: session)
        acted()
    }

    /// True when the key was the panel's, so it does not reach the text field.
    @discardableResult
    func handle(_ key: PanelKey) -> Bool {
        message = nil
        switch key {
        case .up, .down:
            let step = key == .up ? -1 : 1
            switch menu {
            case .actions: menuIndex = max(0, min(choices.count - 1, menuIndex + step))
            case .accounts: menuIndex = max(0, min(accountChoices.count - 1, menuIndex + step))
            case nil:
                panel.move(step)
                selectionChanged()
            }
        case .run:
            switch menu {
            case .actions: if choices.indices.contains(menuIndex) { run(choices[menuIndex].action) }
            case .accounts: if accountChoices.indices.contains(menuIndex) { choose(account: accountChoices[menuIndex]) }
            case nil: run(.open)
            }
        case .terminal: run(.other)
        case .continueElsewhere: run(.continueElsewhere)
        case .back:
            if menu != nil {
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
        case .newSession: run(.newSession)
        case .copy: run(.copy)
        case .jump(let number):
            guard let id = panel.row(number) else { return true }
            panel.selected = id
            run(.open)
        }
        return true
    }
}
