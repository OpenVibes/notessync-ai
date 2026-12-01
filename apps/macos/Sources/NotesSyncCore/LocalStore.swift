import Foundation

public struct LocalSearchHit: Identifiable, Hashable, Sendable {
    public var pageId: String
    public var title: String
    public var icon: String?
    /// Plain text with `<mark>…</mark>` around the matches.
    public var snippet: String
    public var id: String { pageId }
}

public struct StoreChange: Sendable {
    public enum Source: Sendable { case local, sync, reset }
    public var source: Source
    public var pageIDs: Set<String>
}

/// How a pushed result changed the local row.
public enum PushApplyOutcome: Equatable, Sendable {
    /// The server state replaced the local row (and `dirty` was cleared).
    case adopted
    /// The page was edited while the push was in flight: local edits kept, still dirty.
    case keptLocalEdits
    case rejected
    case removed
    case ignored
}

/// The offline-first local database (CONTRACT §5.1): every page with its sync state, an FTS5 index
/// over title + content, and a small key/value table. All access is serialized with a lock, so the UI
/// thread and the sync engine can both use it; the methods are synchronous and fast.
public final class LocalStore: @unchecked Sendable {
    private let db: SQLiteDB
    private let lock = NSRecursiveLock()
    private var observers: [UUID: @Sendable (StoreChange) -> Void] = [:]
    public let path: String

    public static let schemaVersion = 1

    public init(path: String) throws {
        if path != ":memory:" {
            try FileManager.default.createDirectory(
                at: URL(fileURLWithPath: path).deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        self.path = path
        db = try SQLiteDB(path: path)
        try migrate()
    }

    public static func inMemory() throws -> LocalStore { try LocalStore(path: ":memory:") }

    /// `~/Library/Application Support/NotesSync AI/notes.sqlite`
    public static func defaultURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("NotesSync AI", isDirectory: true).appendingPathComponent("notes.sqlite")
    }

    // MARK: Schema

    private func migrate() throws {
        try db.exec("PRAGMA journal_mode = WAL")
        try db.exec("PRAGMA synchronous = NORMAL")
        try db.exec("PRAGMA foreign_keys = ON")
        let version = try db.scalarInt("PRAGMA user_version")
        if version >= LocalStore.schemaVersion { return }
        try db.transaction {
            try db.exec("""
                CREATE TABLE IF NOT EXISTS pages (
                    n INTEGER PRIMARY KEY,
                    id TEXT NOT NULL UNIQUE,
                    parent_id TEXT,
                    title TEXT NOT NULL DEFAULT '',
                    icon TEXT,
                    content TEXT NOT NULL DEFAULT '',
                    sort_order REAL NOT NULL DEFAULT 0,
                    is_favorite INTEGER NOT NULL DEFAULT 0,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL,
                    deleted_at INTEGER,
                    purged INTEGER NOT NULL DEFAULT 0,
                    rev INTEGER NOT NULL DEFAULT 0,
                    seq INTEGER NOT NULL DEFAULT 0,
                    base_rev INTEGER NOT NULL DEFAULT 0,
                    dirty INTEGER NOT NULL DEFAULT 0,
                    local_version INTEGER NOT NULL DEFAULT 0,
                    sync_error TEXT
                );
                CREATE INDEX IF NOT EXISTS pages_parent ON pages(parent_id);
                CREATE INDEX IF NOT EXISTS pages_dirty ON pages(dirty);
                CREATE VIRTUAL TABLE IF NOT EXISTS pages_fts USING fts5(
                    title, content, content='pages', content_rowid='n',
                    tokenize='unicode61 remove_diacritics 2'
                );
                CREATE TRIGGER IF NOT EXISTS pages_ai AFTER INSERT ON pages BEGIN
                    INSERT INTO pages_fts(rowid, title, content) VALUES (new.n, new.title, new.content);
                END;
                CREATE TRIGGER IF NOT EXISTS pages_ad AFTER DELETE ON pages BEGIN
                    INSERT INTO pages_fts(pages_fts, rowid, title, content) VALUES ('delete', old.n, old.title, old.content);
                END;
                CREATE TRIGGER IF NOT EXISTS pages_au AFTER UPDATE ON pages
                WHEN old.title IS NOT new.title OR old.content IS NOT new.content BEGIN
                    INSERT INTO pages_fts(pages_fts, rowid, title, content) VALUES ('delete', old.n, old.title, old.content);
                    INSERT INTO pages_fts(rowid, title, content) VALUES (new.n, new.title, new.content);
                END;
                CREATE TABLE IF NOT EXISTS kv (key TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL);
                """)
            try db.exec("PRAGMA user_version = \(LocalStore.schemaVersion)")
        }
    }

    // MARK: Observers

    public final class ObserverToken: @unchecked Sendable {
        let id = UUID()
        weak var store: LocalStore?
        public func cancel() { store?.removeObserver(id) }
        deinit { cancel() }
    }

    /// `block` is called on whatever thread made the change, after the change is committed.
    public func addObserver(_ block: @escaping @Sendable (StoreChange) -> Void) -> ObserverToken {
        let token = ObserverToken()
        token.store = self
        lock.withLock { observers[token.id] = block }
        return token
    }

    fileprivate func removeObserver(_ id: UUID) { lock.withLock { observers[id] = nil } }

    private func notify(_ change: StoreChange) {
        let blocks = lock.withLock { Array(observers.values) }
        for b in blocks { b(change) }
    }

    // MARK: Key/value

    public func value(for key: String) -> String? {
        lock.withLock { try? db.query("SELECT value FROM kv WHERE key = ?", [.text(key)]) { $0.text(0) }.first }
    }

    public func setValue(_ value: String?, for key: String) {
        lock.withLock {
            if let value {
                try? db.run("INSERT INTO kv(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", [.text(key), .text(value)])
            } else {
                try? db.run("DELETE FROM kv WHERE key = ?", [.text(key)])
            }
        }
    }

    public var cursor: Int {
        get { Int(value(for: "cursor") ?? "") ?? 0 }
        set { setValue(String(newValue), for: "cursor") }
    }

    /// Stable per-install id, created on first use.
    public var deviceId: String {
        lock.withLock {
            if let v = value(for: "device_id") { return v }
            let id = Page.newID()
            setValue(id, for: "device_id")
            return id
        }
    }

    public var serverURL: String? {
        get { value(for: "server_url") }
        set { setValue(newValue, for: "server_url") }
    }

    public var username: String? {
        get { value(for: "username") }
        set { setValue(newValue, for: "username") }
    }

    public var lastSyncAt: Date? {
        get { value(for: "last_sync").flatMap(Double.init).map { Date(timeIntervalSince1970: $0) } }
        set { setValue(newValue.map { String($0.timeIntervalSince1970) }, for: "last_sync") }
    }

    // MARK: Row mapping

    private static let columns = """
        id, parent_id, title, icon, content, sort_order, is_favorite, created_at, updated_at, deleted_at, \
        purged, rev, seq, base_rev, dirty, local_version, sync_error
        """

    private static func row(_ s: Statement) -> LocalPage {
        let page = Page(
            id: s.text(0), parentId: s.optText(1), title: s.text(2), icon: s.optText(3), content: s.text(4),
            sortOrder: s.double(5), isFavorite: s.int(6) != 0, createdAt: Timestamp(millis: s.int(7)),
            updatedAt: Timestamp(millis: s.int(8)), deletedAt: s.optTimestamp(9), purged: s.int(10) != 0,
            rev: Int(s.int(11)), seq: Int(s.int(12)))
        return LocalPage(page: page, baseRev: Int(s.int(13)), dirty: s.int(14) != 0, localVersion: Int(s.int(15)), syncError: s.optText(16))
    }

    private func upsert(_ lp: LocalPage) throws {
        let p = lp.page
        try db.run("""
            INSERT INTO pages (\(LocalStore.columns)) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET
              parent_id = excluded.parent_id, title = excluded.title, icon = excluded.icon,
              content = excluded.content, sort_order = excluded.sort_order, is_favorite = excluded.is_favorite,
              created_at = excluded.created_at, updated_at = excluded.updated_at, deleted_at = excluded.deleted_at,
              purged = excluded.purged, rev = excluded.rev, seq = excluded.seq, base_rev = excluded.base_rev,
              dirty = excluded.dirty, local_version = excluded.local_version, sync_error = excluded.sync_error
            """, [
            .text(p.id), .opt(p.parentId), .text(p.title), .opt(p.icon), .text(p.content), .double(p.sortOrder),
            .bool(p.isFavorite), .int(p.createdAt.millis), .int(p.updatedAt.millis), .opt(p.deletedAt),
            .bool(p.purged), .int(Int64(p.rev)), .int(Int64(p.seq)), .int(Int64(lp.baseRev)), .bool(lp.dirty),
            .int(Int64(lp.localVersion)), .opt(lp.syncError),
        ])
    }

    // MARK: Reads

    public func page(id: String) -> LocalPage? {
        lock.withLock { try? db.query("SELECT \(LocalStore.columns) FROM pages WHERE id = ?", [.text(id)], LocalStore.row).first }
    }

    public func allPages() -> [LocalPage] {
        lock.withLock { (try? db.query("SELECT \(LocalStore.columns) FROM pages", [], LocalStore.row)) ?? [] }
    }

    /// Every page without its content (`content` is empty): cheap enough to reload on every change,
    /// which is what the sidebar tree needs.
    public func allPagesMeta() -> [LocalPage] {
        let cols = LocalStore.columns.replacingOccurrences(of: "content", with: "'' AS content")
        return lock.withLock { (try? db.query("SELECT \(cols) FROM pages", [], LocalStore.row)) ?? [] }
    }

    public func pageCount() -> Int {
        lock.withLock { (try? db.scalarInt("SELECT COUNT(*) FROM pages WHERE purged = 0")) ?? 0 }
    }

    /// Dirty pages, parents before children (so the server never sees a child of an unknown parent).
    public func dirtyPages() -> [LocalPage] {
        lock.withLock {
            let dirty = (try? db.query("SELECT \(LocalStore.columns) FROM pages WHERE dirty = 1", [], LocalStore.row)) ?? []
            if dirty.count < 2 { return dirty }
            let parents = Dictionary(
                uniqueKeysWithValues: ((try? db.query("SELECT id, parent_id FROM pages", [], { ($0.text(0), $0.optText(1)) })) ?? []).map { ($0.0, $0.1) })
            func depth(_ id: String) -> Int {
                var d = 0
                var cur = parents[id] ?? nil
                var guardN = 0
                while let c = cur, guardN < 64 { d += 1; cur = parents[c] ?? nil; guardN += 1 }
                return d
            }
            return dirty.map { ($0, depth($0.id)) }
                .sorted { ($0.1, $0.0.page.createdAt, $0.0.id) < ($1.1, $1.0.page.createdAt, $1.0.id) }
                .map(\.0)
        }
    }

    public func pendingCount() -> Int {
        lock.withLock { (try? db.scalarInt("SELECT COUNT(*) FROM pages WHERE dirty = 1")) ?? 0 }
    }

    public func conflictCount() -> Int {
        lock.withLock {
            (try? db.scalarInt("SELECT COUNT(*) FROM pages WHERE purged = 0 AND deleted_at IS NULL AND title LIKE '%\(Page.conflictSuffix)'")) ?? 0
        }
    }

    public func descendantIDs(of id: String) -> [String] {
        lock.withLock { descendantIDsLocked(of: id) }
    }

    private func descendantIDsLocked(of id: String) -> [String] {
        let rows = (try? db.query("SELECT id, parent_id FROM pages", [], { ($0.text(0), $0.optText(1)) })) ?? []
        var children: [String: [String]] = [:]
        for (cid, pid) in rows { if let pid { children[pid, default: []].append(cid) } }
        var out: [String] = []
        var stack = children[id] ?? []
        var seen: Set<String> = [id]
        while let n = stack.popLast() {
            guard seen.insert(n).inserted else { continue }
            out.append(n)
            stack.append(contentsOf: children[n] ?? [])
        }
        return out
    }

    // MARK: Local edits

    private func siblingSortOrders(parent: String?, excluding: String? = nil) -> [Double] {
        let rows: [Double]
        if let parent {
            rows = (try? db.query("SELECT sort_order FROM pages WHERE parent_id = ? AND purged = 0 AND deleted_at IS NULL AND id != ? ORDER BY sort_order",
                                  [.text(parent), .text(excluding ?? "")]) { $0.double(0) }) ?? []
        } else {
            rows = (try? db.query("SELECT sort_order FROM pages WHERE parent_id IS NULL AND purged = 0 AND deleted_at IS NULL AND id != ? ORDER BY sort_order",
                                  [.text(excluding ?? "")]) { $0.double(0) }) ?? []
        }
        return rows
    }

    @discardableResult
    public func createPage(
        id: String = Page.newID(), parentId: String? = nil, title: String = "", icon: String? = nil,
        content: String = "", sortOrder: Double? = nil, createdAt: Timestamp = .now
    ) -> LocalPage {
        let lp: LocalPage = lock.withLock {
            let order = sortOrder ?? ((siblingSortOrders(parent: parentId).last ?? 0) + SortOrder.step)
            let page = Page(id: id, parentId: parentId, title: title, icon: icon, content: content, sortOrder: order,
                            createdAt: createdAt, updatedAt: createdAt, rev: 0, seq: 0)
            let lp = LocalPage(page: page, baseRev: 0, dirty: true, localVersion: 1)
            try? upsert(lp)
            return lp
        }
        notify(StoreChange(source: .local, pageIDs: [id]))
        return lp
    }

    /// Applies `mutate` to a copy of the page; when something changed, stamps `updated_at`, marks the
    /// page dirty and bumps `local_version`. Returns the stored page (nil if it does not exist).
    @discardableResult
    public func update(id: String, now: Timestamp = .now, _ mutate: (inout Page) -> Void) -> LocalPage? {
        let result: LocalPage? = lock.withLock {
            guard var lp = page(id: id), !lp.page.purged else { return nil }
            let before = lp.page
            mutate(&lp.page)
            lp.page.id = before.id
            guard lp.page != before else { return lp }
            lp.page.updatedAt = max(now, before.updatedAt)
            lp.dirty = true
            lp.localVersion += 1
            try? upsert(lp)
            return lp
        }
        if result != nil { notify(StoreChange(source: .local, pageIDs: [id])) }
        return result
    }

    @discardableResult
    public func setContent(id: String, _ content: String) -> LocalPage? { update(id: id) { $0.content = content } }

    @discardableResult
    public func setTitle(id: String, _ title: String) -> LocalPage? {
        update(id: id) { $0.title = String(title.prefix(500)) }
    }

    @discardableResult
    public func setIcon(id: String, _ icon: String?) -> LocalPage? { update(id: id) { $0.icon = icon } }

    @discardableResult
    public func setFavorite(id: String, _ value: Bool) -> LocalPage? { update(id: id) { $0.isFavorite = value } }

    public func trash(id: String) {
        update(id: id) { if $0.deletedAt == nil { $0.deletedAt = .now } }
    }

    /// Restores a page; when an ancestor is still in the Trash the page moves to the top level.
    public func restore(id: String) {
        let trashedAncestor = lock.withLock { () -> Bool in
            guard let lp = page(id: id) else { return false }
            return ancestorIsTrashedLocked(lp.page.parentId)
        }
        update(id: id) {
            $0.deletedAt = nil
            if trashedAncestor { $0.parentId = nil }
        }
    }

    private func ancestorIsTrashedLocked(_ start: String?) -> Bool {
        var cur = start
        var n = 0
        while let c = cur, n < 64, let p = page(id: c) {
            if p.page.deletedAt != nil || p.page.purged { return true }
            cur = p.page.parentId
            n += 1
        }
        return false
    }

    /// Deletes a page forever. A page the server never saw disappears at once; otherwise it is marked
    /// `purged` and the next push tells the server (which removes the whole subtree).
    public func purge(id: String) {
        var touched: Set<String> = [id]
        lock.withLock {
            guard var lp = page(id: id) else { return }
            let subtree = descendantIDsLocked(of: id)
            if lp.baseRev == 0 && lp.page.rev == 0 {
                // The server never heard of it.
                for d in subtree {
                    guard var child = page(id: d) else { continue }
                    touched.insert(d)
                    if child.baseRev == 0 && child.page.rev == 0 {
                        try? db.run("DELETE FROM pages WHERE id = ?", [.text(d)])
                    } else {
                        child.page.purged = true
                        child.page.title = ""
                        child.page.content = ""
                        child.dirty = true
                        child.localVersion += 1
                        try? upsert(child)
                    }
                }
                try? db.run("DELETE FROM pages WHERE id = ?", [.text(id)])
            } else {
                lp.page.purged = true
                lp.page.title = ""
                lp.page.content = ""
                lp.page.icon = nil
                lp.page.updatedAt = max(.now, lp.page.updatedAt)
                lp.dirty = true
                lp.localVersion += 1
                try? upsert(lp)
                touched.formUnion(subtree)
            }
        }
        notify(StoreChange(source: .local, pageIDs: touched))
    }

    /// Moves `id` under `newParent`, before `beforeSibling` (nil = last). Refuses cycles. Returns false
    /// when nothing happened.
    @discardableResult
    public func move(id: String, toParent newParent: String?, before beforeSibling: String? = nil) -> Bool {
        let order: Double? = lock.withLock {
            guard page(id: id) != nil else { return nil }
            if let np = newParent {
                if np == id || descendantIDsLocked(of: id).contains(np) { return nil }
                guard page(id: np) != nil else { return nil }
            }
            let siblings = (try? db.query(
                newParent == nil
                    ? "SELECT id, sort_order FROM pages WHERE parent_id IS NULL AND purged = 0 AND deleted_at IS NULL AND id != ? ORDER BY sort_order, created_at, id"
                    : "SELECT id, sort_order FROM pages WHERE parent_id = ? AND purged = 0 AND deleted_at IS NULL AND id != ? ORDER BY sort_order, created_at, id",
                newParent == nil ? [.text(id)] : [.text(newParent!), .text(id)]) { ($0.text(0), $0.double(1)) }) ?? []
            if let beforeSibling, let idx = siblings.firstIndex(where: { $0.0 == beforeSibling }) {
                let next = siblings[idx].1
                let prev = idx > 0 ? siblings[idx - 1].1 : nil
                return SortOrder.between(prev, next)
            }
            return SortOrder.after(siblings.last?.1)
        }
        guard let order else { return false }
        update(id: id) {
            $0.parentId = newParent
            $0.sortOrder = order
        }
        return true
    }

    /// Copies a page and its sub-pages. Returns the new root.
    @discardableResult
    public func duplicate(id: String) -> LocalPage? {
        var created: [String] = []
        let root: LocalPage? = lock.withLock {
            guard let src = page(id: id) else { return nil }
            let all = allPages().filter { !$0.page.purged && $0.page.deletedAt == nil }
            var byParent: [String: [LocalPage]] = [:]
            for p in all { if let pid = p.page.parentId { byParent[pid, default: []].append(p) } }
            func copy(_ p: LocalPage, parent: String?, title: String, sort: Double) -> LocalPage {
                let now = Timestamp.now
                let page = Page(parentId: parent, title: title, icon: p.page.icon, content: p.page.content, sortOrder: sort,
                                isFavorite: false, createdAt: now, updatedAt: now)
                let lp = LocalPage(page: page, baseRev: 0, dirty: true, localVersion: 1)
                try? upsert(lp)
                created.append(page.id)
                for child in (byParent[p.page.id] ?? []).sorted(by: { $0.page.sortOrder < $1.page.sortOrder }) {
                    _ = copy(child, parent: page.id, title: child.page.title, sort: child.page.sortOrder)
                }
                return lp
            }
            let siblings = siblingSortOrders(parent: src.page.parentId)
            let after = SortOrder.between(src.page.sortOrder, siblings.first(where: { $0 > src.page.sortOrder }))
            let title = src.page.title.isEmpty ? "" : src.page.title + " (copy)"
            return copy(src, parent: src.page.parentId, title: title, sort: after)
        }
        if root != nil { notify(StoreChange(source: .local, pageIDs: Set(created))) }
        return root
    }

    // MARK: Sync support (CONTRACT §5.4)

    /// Step 1 of §5.4 for one result.
    @discardableResult
    public func applyPushResult(_ result: PushResult, pushedVersion: Int) -> PushApplyOutcome {
        var touched: Set<String> = [result.id]
        let outcome: PushApplyOutcome = lock.withLock {
            var outcome = PushApplyOutcome.ignored
            try? db.transaction {
                guard var local = page(id: result.id) else {
                    // Deleted locally while the push was in flight: still adopt a conflict copy.
                    if let copy = result.conflictCopy {
                        try upsert(LocalPage(page: copy, baseRev: copy.rev))
                        touched.insert(copy.id)
                    }
                    return
                }
                switch result.status {
                case .applied, .merged, .conflict:
                    guard let sp = result.page else { return }
                    if sp.purged {
                        for d in descendantIDsLocked(of: sp.id) { try db.run("DELETE FROM pages WHERE id = ?", [.text(d)]); touched.insert(d) }
                        try db.run("DELETE FROM pages WHERE id = ?", [.text(sp.id)])
                        outcome = .removed
                        return
                    }
                    if local.localVersion == pushedVersion {
                        local.page = sp
                        local.baseRev = sp.rev
                        local.dirty = false
                        local.syncError = nil
                        outcome = .adopted
                    } else {
                        // Edited while the push was in flight: keep the edits, remember the new base.
                        local.baseRev = sp.rev
                        local.page.rev = sp.rev
                        local.page.seq = sp.seq
                        local.dirty = true
                        outcome = .keptLocalEdits
                    }
                    try upsert(local)
                    if let copy = result.conflictCopy {
                        var stored = LocalPage(page: copy, baseRev: copy.rev)
                        if let existing = page(id: copy.id), existing.dirty { stored = existing }
                        try upsert(stored)
                        touched.insert(copy.id)
                    }
                case .rejected:
                    local.syncError = result.error ?? "The server rejected this change."
                    if local.localVersion == pushedVersion { local.dirty = false }
                    try upsert(local)
                    outcome = .rejected
                }
            }
            return outcome
        }
        notify(StoreChange(source: .sync, pageIDs: touched))
        return outcome
    }

    /// A whole request for this page failed with a "your request is invalid" error: show an error
    /// badge and stop retrying until the user edits it again.
    public func recordPushFailure(id: String, message: String, pushedVersion: Int) {
        lock.withLock {
            guard var lp = page(id: id) else { return }
            lp.syncError = message
            if lp.localVersion == pushedVersion { lp.dirty = false }
            try? upsert(lp)
        }
        notify(StoreChange(source: .sync, pageIDs: [id]))
    }

    /// Step 2 of §5.4: merge a pulled batch and save the cursor, atomically.
    public func applyPulled(_ pages: [Page], cursor newCursor: Int) {
        var touched: Set<String> = []
        lock.withLock {
            try? db.transaction {
                for sp in pages {
                    touched.insert(sp.id)
                    if sp.purged {
                        for d in descendantIDsLocked(of: sp.id) { try db.run("DELETE FROM pages WHERE id = ?", [.text(d)]); touched.insert(d) }
                        try db.run("DELETE FROM pages WHERE id = ?", [.text(sp.id)])
                        continue
                    }
                    if let local = page(id: sp.id) {
                        if local.dirty { continue }  // the next push merges server-side
                        try upsert(LocalPage(page: sp, baseRev: sp.rev, dirty: false, localVersion: local.localVersion, syncError: nil))
                    } else {
                        try upsert(LocalPage(page: sp, baseRev: sp.rev))
                    }
                }
                if newCursor > cursor { cursor = newCursor }
            }
        }
        if !touched.isEmpty { notify(StoreChange(source: .sync, pageIDs: touched)) }
    }

    /// Log out: drop every page and the sync position. Keeps the device id and server URL.
    public func wipe() {
        lock.withLock {
            try? db.transaction {
                try db.run("DELETE FROM pages")
                try db.run("DELETE FROM kv WHERE key IN ('cursor', 'last_sync', 'username')")
                try db.run("INSERT INTO pages_fts(pages_fts) VALUES ('rebuild')")
            }
        }
        notify(StoreChange(source: .reset, pageIDs: []))
    }

    // MARK: Search (offline: FTS5)

    public func search(_ query: String, limit: Int = 20) -> [LocalSearchHit] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        return lock.withLock {
            let trashed = trashedIDsLocked()
            var hits: [LocalSearchHit] = []
            var seen: Set<String> = []

            // Title contains (case-insensitive): what a quick switcher expects.
            let like = "%" + q.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_") + "%"
            let titleRows = (try? db.query(
                "SELECT id, title, icon, content FROM pages WHERE purged = 0 AND deleted_at IS NULL AND title LIKE ? ESCAPE '\\' ORDER BY updated_at DESC LIMIT ?",
                [.text(like), .int(Int64(limit))]) { ($0.text(0), $0.text(1), $0.optText(2), $0.text(3)) }) ?? []
            for (id, title, icon, content) in titleRows where !trashed.contains(id) {
                if seen.insert(id).inserted {
                    hits.append(LocalSearchHit(pageId: id, title: title, icon: icon, snippet: LocalStore.plainSnippet(content)))
                }
            }

            let tokens = q.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
            if !tokens.isEmpty {
                let match = tokens.enumerated().map { idx, t in
                    "\"\(t)\"" + (idx == tokens.count - 1 ? "*" : "")
                }.joined(separator: " ")
                let rows = (try? db.query("""
                    SELECT p.id, p.title, p.icon, snippet(pages_fts, 1, '<mark>', '</mark>', '…', 14)
                    FROM pages_fts JOIN pages p ON p.n = pages_fts.rowid
                    WHERE pages_fts MATCH ? AND p.purged = 0 AND p.deleted_at IS NULL
                    ORDER BY bm25(pages_fts, 8.0, 1.0) LIMIT ?
                    """, [.text(match), .int(Int64(limit * 2))]) { ($0.text(0), $0.text(1), $0.optText(2), $0.text(3)) }) ?? []
                for (id, title, icon, snippet) in rows where !trashed.contains(id) {
                    if seen.insert(id).inserted {
                        hits.append(LocalSearchHit(pageId: id, title: title, icon: icon, snippet: snippet))
                    }
                }
            }
            return Array(hits.prefix(limit))
        }
    }

    /// Most recently edited live pages.
    public func recent(limit: Int = 10) -> [LocalPage] {
        lock.withLock {
            let trashed = trashedIDsLocked()
            let rows = (try? db.query(
                "SELECT \(LocalStore.columns) FROM pages WHERE purged = 0 AND deleted_at IS NULL ORDER BY updated_at DESC LIMIT ?",
                [.int(Int64(limit * 3))], LocalStore.row)) ?? []
            return Array(rows.filter { !trashed.contains($0.id) }.prefix(limit))
        }
    }

    /// Ids of pages that are trashed or sit under a trashed/purged page.
    private func trashedIDsLocked() -> Set<String> {
        let rows = (try? db.query("SELECT id, parent_id, deleted_at IS NOT NULL OR purged = 1 FROM pages", [], { ($0.text(0), $0.optText(1), $0.int(2) != 0) })) ?? []
        var parent: [String: String?] = [:]
        var bad: Set<String> = []
        for (id, pid, isBad) in rows {
            parent[id] = pid
            if isBad { bad.insert(id) }
        }
        var result: Set<String> = []
        for (id, _, _) in rows {
            var cur: String? = id
            var n = 0
            while let c = cur, n < 64 {
                if bad.contains(c) { result.insert(id); break }
                cur = parent[c] ?? nil
                n += 1
            }
        }
        return result
    }

    static func plainSnippet(_ content: String) -> String {
        let flat = content.replacingOccurrences(of: "\n", with: " ")
        return String(flat.prefix(140))
    }
}

// MARK: - Sort order (CONTRACT §2.1)

public enum SortOrder {
    public static let step = 1024.0

    public static func after(_ last: Double?) -> Double { (last ?? 0) + step }
    public static func before(_ first: Double?) -> Double { (first ?? step) - step }

    /// Between `a` and `b` (either may be missing).
    public static func between(_ a: Double?, _ b: Double?) -> Double {
        switch (a, b) {
        case let (a?, b?): return (a + b) / 2
        case let (a?, nil): return a + step
        case let (nil, b?): return b - step
        default: return step
        }
    }
}
