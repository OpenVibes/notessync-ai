import AppKit
import Observation
import SwiftUI
import NotesSyncCore

enum Destination: Hashable {
    case page(String)
    case trash
}

struct SwitcherResult: Identifiable, Hashable {
    enum Source { case recent, local, server }
    var pageID: String
    var title: String
    var icon: String?
    var snippet: String
    var path: String
    var source: Source
    var id: String { pageID }
}

/// Everything the window shows: the session, the page tree, the open page, sync status and UI flags.
@MainActor
@Observable
final class AppModel {
    // Services
    let store: LocalStore
    let tokens: TokenStore
    private(set) var api: APIClient?
    private(set) var coordinator: SyncCoordinator?
    let editor = EditorModel()
    let ai = AIModel()
    @ObservationIgnored private var storeObserver: LocalStore.ObserverToken?
    @ObservationIgnored private var refreshScheduled = false
    @ObservationIgnored private var activationObservers: [NSObjectProtocol] = []

    // Session
    private(set) var isLoggedIn = false
    var sessionExpired = false
    var serverURLString: String
    var knownUsername: String

    // Data
    private(set) var tree = PageTree([])
    var destination: Destination?
    private(set) var history: [Destination] = []
    private(set) var historyIndex = -1
    var expanded: Set<String> = []
    var syncStatus = SyncStatus()

    // UI state
    var showQuickSwitcher = false
    var showInspector = false
    var renamingID: String?
    var iconPickerFor: String?
    var draggingPageID: String?
    var pagePicker: PagePicker?
    var transformJob: AIJob?
    var confirmLogout = false
    var toast: String?
    var focusAskField = 0

    init(store: LocalStore, tokens: TokenStore) {
        self.store = store
        self.tokens = tokens
        serverURLString = store.serverURL ?? ""
        knownUsername = store.username ?? ""
        editor.store = store
        wireEditor()
        ai.app = self
        storeObserver = store.addObserver { [weak self] change in
            Task { @MainActor in self?.storeDidChange(change) }
        }
        refreshTree()
        observeActivation()
    }

    /// Default app model: SQLite file in Application Support, Keychain tokens.
    static func live() -> AppModel {
        let store: LocalStore
        do { store = try LocalStore(path: LocalStore.defaultURL().path) } catch {
            // Never lose the app over a corrupt file: start with a fresh one next to it.
            let url = LocalStore.defaultURL().deletingLastPathComponent().appendingPathComponent("notes-recovered-\(Int(Date().timeIntervalSince1970)).sqlite")
            store = (try? LocalStore(path: url.path)) ?? (try! LocalStore.inMemory())
        }
        return AppModel(store: store, tokens: KeychainTokenStore())
    }

    private func wireEditor() {
        editor.onEdited = { [weak self] in self?.coordinator?.noteLocalEdit() }
        editor.onOpenPage = { [weak self] id in self?.open(id) }
        editor.onAskAI = { [weak self] in self?.openAsk() }
        editor.onAIAction = { [weak self] action in self?.startTransform(action) }
        editor.onPickPage = { [weak self] pick in self?.pagePicker = PagePicker(onPick: pick) }
    }

    private func observeActivation() {
        let nc = NotificationCenter.default
        activationObservers.append(nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.coordinator?.setActive(true) }
        })
        activationObservers.append(nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.coordinator?.setActive(false) }
        })
    }

    // MARK: Session

    /// Called once at launch: resumes the stored session (works offline) or leaves the login sheet up.
    func bootstrap() {
        guard !isLoggedIn else { return }
        if let url = store.serverURL.flatMap(APIClient.normalizeServerURL), tokens.load() != nil {
            attach(url: url)
            isLoggedIn = true
            startSync()
            restoreLastPage()
        } else {
            isLoggedIn = false
            if tokens.load() == nil, store.pageCount() > 0, store.username != nil { sessionExpired = true }
        }
    }

    private func attach(url: URL) {
        let client = APIClient(baseURL: url, tokens: tokens)
        api = client
        Task { [weak self] in await client.setSessionLostHandler { Task { @MainActor in self?.sessionLost() } } }
    }

    private func startSync() {
        guard let api else { return }
        coordinator?.stop()
        let engine = SyncEngine(store: store, api: api)
        let c = SyncCoordinator(engine: engine, store: store)
        c.onStatus = { [weak self] status in self?.syncStatus = status }
        coordinator = c
        c.start()
    }

    func sessionLost() {
        coordinator?.stop()
        isLoggedIn = false
        sessionExpired = true
        syncStatus.state = .needsLogin
    }

    /// Log in or register. Throws an `APIError` with a user-presentable message.
    func authenticate(serverURL: String, username: String, password: String, register: Bool) async throws {
        guard let url = APIClient.normalizeServerURL(serverURL) else { throw APIError.badURL }
        let client = APIClient(baseURL: url, tokens: tokens)
        let deviceName = Host.current().localizedName ?? "Mac"
        let user = username.trimmingCharacters(in: .whitespaces).lowercased()
        let response = register
            ? try await client.register(username: user, password: password, deviceName: deviceName)
            : try await client.login(username: user, password: password, deviceName: deviceName)
        // Notes on this Mac belong to someone else: they must not leak into this account.
        if let old = store.username, old != response.user.username { store.wipe() }
        store.serverURL = url.absoluteString
        store.username = response.user.username
        serverURLString = url.absoluteString
        knownUsername = response.user.username
        api = client
        Task { [weak self] in await client.setSessionLostHandler { Task { @MainActor in self?.sessionLost() } } }
        sessionExpired = false
        isLoggedIn = true
        startSync()
        refreshTree()
        restoreLastPage()
    }

    func logout() async {
        coordinator?.stop()
        coordinator = nil
        if let api { await api.logout() }
        tokens.clear()
        store.wipe()
        api = nil
        isLoggedIn = false
        sessionExpired = false
        destination = nil
        history = []
        historyIndex = -1
        editor.load(pageID: nil)
        ai.reset()
        knownUsername = ""
        syncStatus = SyncStatus()
        refreshTree()
    }

    func syncNow() { coordinator?.syncNow() }

    /// Snapshot/self-test only: pretend to be logged in without a server.
    func installDemoSession(username: String) {
        knownUsername = username
        serverURLString = "http://my-server:8800"
        isLoggedIn = true
        syncStatus = SyncStatus(state: .synced, lastSync: Date().addingTimeInterval(-95), pending: store.pendingCount(), conflicts: store.conflictCount())
        refreshTree()
    }

    func debugLogOut() { isLoggedIn = false }

    func updateServerURL(_ raw: String) async -> String? {
        guard let url = APIClient.normalizeServerURL(raw) else { return "That is not a valid server URL." }
        store.serverURL = url.absoluteString
        serverURLString = url.absoluteString
        if let api { await api.setBaseURL(url) }
        do {
            _ = try await (api ?? APIClient(baseURL: url, tokens: tokens)).health()
            syncNow()
            return nil
        } catch let e as APIError {
            return e.localizedDescription
        } catch { return error.localizedDescription }
    }

    // MARK: Store changes

    private func storeDidChange(_ change: StoreChange) {
        if change.source == .reset { refreshTree(); return }
        scheduleRefresh()
        if let id = currentPageID, change.pageIDs.contains(id) {
            if let lp = store.page(id: id) {
                if lp.page.purged { return }
                editor.readOnly = lp.page.deletedAt != nil || !tree.isLive(id) && tree.page(id) != nil
                if change.source == .sync { editor.storeChanged(lp) }
            }
        }
        if change.source == .local { coordinator?.publish() }
    }

    private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) { [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            self.refreshTree()
        }
    }

    func refreshTree() {
        tree = PageTree(store.allPagesMeta())
        if case .page(let id) = destination {
            if tree.page(id) == nil {
                destination = nil
                editor.load(pageID: nil)
            } else {
                editor.readOnly = !tree.isLive(id)
            }
        }
        if syncStatus.pending != store.pendingCount() || syncStatus.conflicts != store.conflictCount() {
            coordinator?.publish()
        }
    }

    // MARK: Navigation

    var currentPageID: String? {
        if case .page(let id) = destination { return id }
        return nil
    }

    var currentPage: LocalPage? { currentPageID.flatMap { tree.page($0) } }
    var canGoBack: Bool { historyIndex > 0 }
    var canGoForward: Bool { historyIndex >= 0 && historyIndex < history.count - 1 }

    func select(_ dest: Destination?) {
        guard let dest else { return }
        switch dest {
        case .page(let id): open(id)
        case .trash: show(.trash, record: true)
        }
    }

    func open(_ id: String, record: Bool = true) {
        guard tree.page(id) != nil || store.page(id: id) != nil else { return }
        if tree.page(id) == nil { refreshTree() }
        show(.page(id), record: record)
    }

    private func show(_ dest: Destination, record: Bool) {
        if destination == dest, record { return }
        destination = dest
        if record {
            if historyIndex < history.count - 1 { history.removeSubrange((historyIndex + 1)...) }
            history.append(dest)
            if history.count > 100 { history.removeFirst(history.count - 100) }
            historyIndex = history.count - 1
        }
        switch dest {
        case .page(let id):
            editor.readOnly = !tree.isLive(id)
            editor.load(pageID: id)
            expanded.formUnion(tree.ancestors(of: id).map(\.id))
            store.setValue(id, for: "last_page")
            ai.pageChanged(to: id)
        case .trash:
            editor.load(pageID: nil)
        }
    }

    func goBack() {
        guard canGoBack else { return }
        historyIndex -= 1
        applyHistory()
    }

    func goForward() {
        guard canGoForward else { return }
        historyIndex += 1
        applyHistory()
    }

    private func applyHistory() {
        var i = historyIndex
        // Skip pages that no longer exist.
        while i >= 0, i < history.count, case .page(let id) = history[i], tree.page(id) == nil { history.remove(at: i); if i >= history.count { i -= 1 } }
        historyIndex = max(0, min(i, history.count - 1))
        guard history.indices.contains(historyIndex) else { return }
        show(history[historyIndex], record: false)
    }

    private func restoreLastPage() {
        guard destination == nil else { return }
        if let id = store.value(for: "last_page"), tree.isLive(id) { open(id) }
        else if let first = tree.roots().first { open(first.id) }
    }

    // MARK: Page actions

    @discardableResult
    func newPage(parent: String? = nil, title: String = "") -> String {
        let p = store.createPage(parentId: parent, title: title)
        if let parent { expanded.insert(parent) }
        refreshTree()
        open(p.id)
        editor.focusTitle()
        coordinator?.noteLocalEdit()
        return p.id
    }

    func rename(_ id: String, to title: String) {
        store.setTitle(id: id, title)
        coordinator?.noteLocalEdit()
        if id == currentPageID { editor.title = title }
    }

    func setIcon(_ id: String, _ icon: String?) {
        store.setIcon(id: id, icon)
        coordinator?.noteLocalEdit()
    }

    func toggleFavorite(_ id: String) {
        let now = tree.page(id)?.page.isFavorite ?? false
        store.setFavorite(id: id, !now)
        coordinator?.noteLocalEdit()
    }

    func duplicate(_ id: String) {
        if let copy = store.duplicate(id: id) {
            refreshTree()
            open(copy.id)
            coordinator?.noteLocalEdit()
        }
    }

    func moveToTrash(_ id: String) {
        let parent = tree.page(id)?.page.parentId
        store.trash(id: id)
        refreshTree()
        coordinator?.noteLocalEdit()
        if let cur = currentPageID, cur == id || tree.ancestors(of: cur).contains(where: { $0.id == id }) {
            if let parent, tree.isLive(parent) { open(parent) } else if let first = tree.roots().first { open(first.id) } else { destination = nil; editor.load(pageID: nil) }
        }
        showToast("Moved to Trash")
    }

    func restore(_ id: String) {
        store.restore(id: id)
        refreshTree()
        coordinator?.noteLocalEdit()
        showToast("Restored")
    }

    func deleteForever(_ id: String) {
        store.purge(id: id)
        refreshTree()
        coordinator?.noteLocalEdit()
    }

    func emptyTrash() {
        for p in tree.trashRoots() { store.purge(id: p.id) }
        refreshTree()
        coordinator?.noteLocalEdit()
    }

    /// Drag and drop in the sidebar.
    func movePage(_ id: String, toParent parent: String?, before sibling: String?) {
        if store.move(id: id, toParent: parent, before: sibling) {
            if let parent { expanded.insert(parent) }
            refreshTree()
            coordinator?.noteLocalEdit()
        }
    }

    func showToast(_ text: String) {
        toast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in
            if self?.toast == text { self?.toast = nil }
        }
    }

    // MARK: Search

    func recentResults(limit: Int = 8) -> [SwitcherResult] {
        store.recent(limit: limit).map { result(from: $0, snippet: "", source: .recent) }
    }

    func localResults(_ query: String) -> [SwitcherResult] {
        store.search(query, limit: 20).compactMap { hit in
            guard let lp = tree.page(hit.pageId) else { return nil }
            return SwitcherResult(pageID: hit.pageId, title: lp.page.displayTitle, icon: lp.page.icon, snippet: hit.snippet, path: pathString(hit.pageId), source: .local)
        }
    }

    func serverResults(_ query: String) async -> [SwitcherResult]? {
        guard let api else { return nil }
        do {
            let r = try await api.search(query, mode: "hybrid", limit: 20)
            return r.results.compactMap { hit in
                guard let lp = tree.page(hit.pageId), tree.isLive(hit.pageId) else { return nil }
                let heading = hit.headingPath.joined(separator: " › ")
                let path = pathString(hit.pageId)
                return SwitcherResult(pageID: hit.pageId, title: lp.page.displayTitle, icon: lp.page.icon, snippet: hit.snippet,
                                      path: heading.isEmpty ? path : path + (path.isEmpty ? "" : " · ") + heading, source: .server)
            }
        } catch { return nil }
    }

    private func result(from lp: LocalPage, snippet: String, source: SwitcherResult.Source) -> SwitcherResult {
        SwitcherResult(pageID: lp.id, title: lp.page.displayTitle, icon: lp.page.icon, snippet: snippet, path: pathString(lp.id), source: source)
    }

    func pathString(_ id: String) -> String {
        tree.ancestors(of: id).map { $0.page.displayTitle }.joined(separator: " › ")
    }

    // MARK: AI

    var aiAvailable: Bool { api != nil && isLoggedIn && syncStatus.state != .offline }

    func openAsk() {
        showInspector = true
        focusAskField += 1
    }

    func startTransform(_ action: TransformAction) {
        guard let pageID = currentPageID else { return }
        let target: AIJob.Target = editor.selection.map { .selection($0) } ?? .page
        transformJob = AIJob(action: action, target: target, pageID: pageID)
    }
}
