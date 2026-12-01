import XCTest
@testable import NotesSyncCore

/// A tiny in-memory server that follows CONTRACT §5, with scripted outcomes per page.
final class FakeServer: SyncAPI, @unchecked Sendable {
    enum Outcome {
        case apply
        case merge(content: String)
        case conflict(serverContent: String)
        case reject(String)
    }

    private let lock = NSLock()
    private var _pages: [String: Page] = [:]
    private var seq = 0
    private var _pushes: [[PushChange]] = []
    private var _pullSince: [Int] = []
    var outcomes: [String: Outcome] = [:]
    var failure: APIError?
    /// Called inside `push`, after the request is recorded and before the answer is built.
    var duringPush: (@Sendable ([PushChange]) async -> Void)?
    /// Makes any batch containing this id fail with 422 (single pushes of it fail too).
    var poisonedID: String?
    var pullPageSize: Int?

    var pages: [String: Page] { lock.withLock { _pages } }
    var pushes: [[PushChange]] { lock.withLock { _pushes } }
    var pullSince: [Int] { lock.withLock { _pullSince } }

    func seed(_ page: Page) -> Page {
        lock.withLock {
            seq += 1
            var p = page
            p.rev = max(1, p.rev)
            p.seq = seq
            _pages[p.id] = p
            return p
        }
    }

    func bump(_ page: Page) -> Page {
        lock.withLock {
            seq += 1
            var p = page
            p.seq = seq
            _pages[p.id] = p
            return p
        }
    }

    func push(deviceId: String, changes: [PushChange]) async throws -> PushResponse {
        lock.withLock { _pushes.append(changes) }
        if let failure { throw failure }
        if let poisonedID, changes.contains(where: { $0.id == poisonedID }) {
            throw APIError.server(status: 422, code: "invalid_request", message: "title too long")
        }
        await duringPush?(changes)
        var results: [PushResult] = []
        for c in changes {
            let current = lock.withLock { _pages[c.id] }
            func fields(_ base: Page) -> Page {
                var p = base
                p.parentId = c.parentId; p.title = c.title; p.icon = c.icon; p.content = c.content
                p.sortOrder = c.sortOrder; p.isFavorite = c.isFavorite; p.createdAt = c.createdAt
                p.updatedAt = c.updatedAt; p.deletedAt = c.deletedAt; p.purged = c.purged
                return p
            }
            if c.purged {
                var tomb = fields(current ?? Page(id: c.id))
                tomb.title = ""; tomb.content = ""
                tomb.rev = (current?.rev ?? 0) + 1
                results.append(PushResult(id: c.id, status: .applied, page: bump(tomb)))
                continue
            }
            switch outcomes[c.id] ?? .apply {
            case .reject(let why):
                results.append(PushResult(id: c.id, status: .rejected, error: why))
            case .merge(let content):
                var p = fields(current ?? Page(id: c.id))
                p.content = content
                p.rev = (current?.rev ?? 0) + 1
                results.append(PushResult(id: c.id, status: .merged, page: bump(p)))
            case .conflict(let serverContent):
                var p = current ?? Page(id: c.id)
                p.content = serverContent
                p.rev += 1
                let copy = Page(parentId: c.parentId, title: c.title + " (conflict copy)", content: c.content,
                                sortOrder: c.sortOrder + 1, createdAt: .now, rev: 1)
                results.append(PushResult(id: c.id, status: .conflict, page: bump(p), conflictCopy: bump(copy)))
            case .apply:
                var p = fields(current ?? Page(id: c.id))
                p.rev = (current?.rev ?? 0) + 1
                results.append(PushResult(id: c.id, status: .applied, page: bump(p)))
            }
        }
        return PushResponse(results: results, cursor: lock.withLock { seq })
    }

    func pull(since: Int, limit: Int) async throws -> PullResponse {
        lock.withLock { _pullSince.append(since) }
        if let failure { throw failure }
        let all = lock.withLock { _pages.values.filter { $0.seq > since }.sorted { $0.seq < $1.seq } }
        let size = min(limit, pullPageSize ?? limit)
        let batch = Array(all.prefix(size))
        return PullResponse(pages: batch, cursor: batch.last?.seq ?? since, hasMore: all.count > batch.count)
    }
}

final class SyncEngineTests: XCTestCase {
    var store: LocalStore!
    var server: FakeServer!
    var engine: SyncEngine!

    override func setUp() async throws {
        store = try LocalStore.inMemory()
        server = FakeServer()
        engine = SyncEngine(store: store, api: server)
    }

    /// Puts a page on the server and pulls it, so the local copy is synced and clean.
    @discardableResult
    func syncedPage(title: String = "T", content: String = "base") async -> LocalPage {
        let seeded = server.seed(Page(title: title, content: content))
        _ = await engine.sync()
        return store.page(id: seeded.id)!
    }

    func testNewPageIsPushedAndAdopted() async {
        let p = store.createPage(title: "New", content: "hello")
        let report = await engine.sync()
        XCTAssertEqual(report.state, .synced)
        XCTAssertEqual(report.applied, 1)
        let sent = server.pushes.first?.first
        XCTAssertEqual(sent?.id, p.id)
        XCTAssertEqual(sent?.baseRev, 0)
        let local = store.page(id: p.id)!
        XCTAssertFalse(local.dirty)
        XCTAssertEqual(local.baseRev, 1)
        XCTAssertEqual(local.page.rev, 1)
        XCTAssertEqual(local.page.seq, 1)
        XCTAssertEqual(store.cursor, 1)
        XCTAssertNotNil(store.lastSyncAt)
        // Nothing left to push the next time.
        _ = await engine.sync()
        XCTAssertEqual(server.pushes.count, 1)
    }

    func testPushSendsBaseRevOfTheEditedPage() async {
        let p = await syncedPage()
        store.setContent(id: p.id, "edited")
        _ = await engine.sync()
        let change = server.pushes.last!.first!
        XCTAssertEqual(change.baseRev, 1)
        XCTAssertEqual(change.content, "edited")
        XCTAssertEqual(store.page(id: p.id)?.page.rev, 2)
    }

    func testMergedResultIsAdopted() async {
        let p = await syncedPage()
        server.outcomes[p.id] = .merge(content: "merged by server")
        store.setContent(id: p.id, "my edit")
        let report = await engine.sync()
        XCTAssertEqual(report.merged, 1)
        let local = store.page(id: p.id)!
        XCTAssertEqual(local.page.content, "merged by server")
        XCTAssertFalse(local.dirty)
        XCTAssertEqual(local.baseRev, local.page.rev)
    }

    func testConflictCopyIsInsertedNextToTheOriginal() async {
        let p = await syncedPage(title: "Plan")
        server.outcomes[p.id] = .conflict(serverContent: "server version")
        store.setContent(id: p.id, "local version")
        let report = await engine.sync()
        XCTAssertEqual(report.conflicts, 1)
        XCTAssertEqual(store.page(id: p.id)?.page.content, "server version")
        let copy = store.allPages().first { $0.page.isConflictCopy }
        XCTAssertNotNil(copy)
        XCTAssertEqual(copy?.page.title, "Plan (conflict copy)")
        XCTAssertEqual(copy?.page.content, "local version")
        XCTAssertEqual(copy?.dirty, false)
        XCTAssertEqual(copy?.baseRev, 1)
        XCTAssertEqual(store.conflictCount(), 1)
    }

    func testRejectedKeepsLocalCopyAndShowsError() async {
        let p = store.createPage(title: "Bad", content: "x")
        server.outcomes[p.id] = .reject("cycle detected")
        let report = await engine.sync()
        XCTAssertEqual(report.rejected, 1)
        let local = store.page(id: p.id)!
        XCTAssertFalse(local.dirty)
        XCTAssertEqual(local.syncError, "cycle detected")
        XCTAssertEqual(local.page.content, "x")
        // Not retried until edited again.
        _ = await engine.sync()
        XCTAssertEqual(server.pushes.count, 1)
        server.outcomes[p.id] = .apply
        store.setContent(id: p.id, "fixed")
        _ = await engine.sync()
        XCTAssertNil(store.page(id: p.id)?.syncError)
        XCTAssertEqual(server.pushes.count, 2)
    }

    func testEditDuringInFlightPushIsKept() async {
        let p = await syncedPage()
        store.setContent(id: p.id, "first edit")
        let store = self.store!
        server.duringPush = { _ in
            store.setContent(id: p.id, "typed while pushing")
        }
        _ = await engine.sync()
        server.duringPush = nil
        // The server accepted "first edit" (rev 2), but the user kept typing.
        let mid = store.page(id: p.id)!
        XCTAssertEqual(server.pages[p.id]?.content, "first edit")
        XCTAssertEqual(mid.page.content, "typed while pushing", "the newer local edit must not be overwritten")
        XCTAssertEqual(mid.baseRev, 2, "base moves to the server's rev so the next push merges")
    }

    func testEditDuringPushIsPushedByTheFollowUpPass() async {
        let p = await syncedPage()
        store.setContent(id: p.id, "first")
        let store = self.store!
        let once = Box(true)
        server.duringPush = { _ in
            if once.value {
                once.value = false
                store.setContent(id: p.id, "second")
            }
        }
        // First pass leaves the page dirty; a later sync (debounce) pushes it with the new base.
        _ = await engine.sync()
        XCTAssertTrue(store.page(id: p.id)!.dirty)
        _ = await engine.sync()
        XCTAssertFalse(store.page(id: p.id)!.dirty)
        XCTAssertEqual(server.pages[p.id]?.content, "second")
        XCTAssertEqual(server.pushes.last?.first?.baseRev, 2)
    }

    func testPullOverwritesCleanPagesAndSavesCursor() async {
        let a = await syncedPage(title: "A", content: "one")
        var updated = server.pages[a.id]!
        updated.content = "two"
        updated.rev += 1
        _ = server.bump(updated)
        _ = await engine.sync()
        let local = store.page(id: a.id)!
        XCTAssertEqual(local.page.content, "two")
        XCTAssertEqual(local.baseRev, 2)
        XCTAssertFalse(local.dirty)
        XCTAssertEqual(store.cursor, server.pages[a.id]!.seq)
    }

    func testPullOfDirtyPageLeavesLocalEditsAlone() async {
        let a = await syncedPage(content: "base")
        // Another device edits; meanwhile this one has unsynced edits and the push fails to go out (offline).
        var remote = server.pages[a.id]!
        remote.content = "remote edit"
        remote.rev += 1
        _ = server.bump(remote)
        store.setContent(id: a.id, "local edit")
        let before = store.page(id: a.id)!
        // Apply the pull directly (what happens when push and pull interleave).
        store.applyPulled([server.pages[a.id]!], cursor: server.pages[a.id]!.seq)
        let after = store.page(id: a.id)!
        XCTAssertEqual(after.page.content, "local edit")
        XCTAssertEqual(after.baseRev, before.baseRev, "base_rev stays so the next push merges")
        XCTAssertTrue(after.dirty)
        XCTAssertEqual(store.cursor, server.pages[a.id]!.seq)
    }

    func testPullAfterPushDoesNotClobberNewEdits() async {
        // Push is offline-skipped; edit stays dirty; pull then runs and must not overwrite.
        let a = await syncedPage(content: "base")
        store.setContent(id: a.id, "local")
        server.failure = nil
        var remote = server.pages[a.id]!
        remote.content = "remote"
        remote.rev += 1
        _ = server.bump(remote)
        server.outcomes[a.id] = .merge(content: "local + remote")
        _ = await engine.sync()
        XCTAssertEqual(store.page(id: a.id)?.page.content, "local + remote")
    }

    func testPurgedTombstoneRemovesLocalPageAndDescendants() async {
        let a = await syncedPage(title: "A")
        let kid = server.seed(Page(parentId: a.id, title: "kid"))
        _ = await engine.sync()
        XCTAssertNotNil(store.page(id: kid.id))
        var tomb = server.pages[a.id]!
        tomb.purged = true; tomb.title = ""; tomb.content = ""; tomb.rev += 1
        _ = server.bump(tomb)
        _ = await engine.sync()
        XCTAssertNil(store.page(id: a.id))
        XCTAssertNil(store.page(id: kid.id), "descendants of a purged page go too")
    }

    func testLocalPurgeIsPushedThenRemoved() async {
        let a = await syncedPage(title: "Gone")
        store.purge(id: a.id)
        XCTAssertTrue(store.page(id: a.id)!.dirty)
        _ = await engine.sync()
        let sent = server.pushes.last!.first!
        XCTAssertTrue(sent.purged)
        XCTAssertNil(store.page(id: a.id), "removed once the server confirmed")
        XCTAssertEqual(store.pendingCount(), 0)
    }

    func testPushesInBatchesOf100ParentsFirst() async {
        let root = store.createPage(title: "root")
        var last = root
        for i in 0..<249 { last = store.createPage(parentId: i % 2 == 0 ? root.id : last.id, title: "p\(i)") }
        let report = await engine.sync()
        XCTAssertEqual(report.state, .synced)
        XCTAssertEqual(server.pushes.map(\.count), [100, 100, 50])
        // Every page appears after its parent.
        var seen: Set<String> = []
        for batch in server.pushes {
            for c in batch {
                if let pid = c.parentId { XCTAssertTrue(seen.contains(pid), "child sent before its parent") }
                seen.insert(c.id)
            }
        }
        XCTAssertEqual(store.pendingCount(), 0)
    }

    func testOfflineKeepsEditsQueued() async {
        let p = store.createPage(title: "queued")
        server.failure = .offline("No internet connection.")
        let report = await engine.sync()
        XCTAssertEqual(report.state, .offline)
        XCTAssertTrue(store.page(id: p.id)!.dirty)
        XCTAssertNil(store.lastSyncAt)
        server.failure = nil
        let again = await engine.sync()
        XCTAssertEqual(again.state, .synced)
        XCTAssertFalse(store.page(id: p.id)!.dirty)
    }

    func testAuthFailureReportsNeedsLogin() async {
        store.createPage(title: "x")
        server.failure = .sessionExpired
        let report = await engine.sync()
        XCTAssertEqual(report.state, .needsLogin)
        server.failure = .server(status: 500, code: "internal", message: "boom")
        let r2 = await engine.sync()
        XCTAssertEqual(r2.state, .error("boom"))
    }

    func testOneInvalidPageDoesNotBlockTheBatch() async {
        let good1 = store.createPage(title: "good 1")
        let bad = store.createPage(title: "bad")
        let good2 = store.createPage(title: "good 2")
        server.poisonedID = bad.id
        let report = await engine.sync()
        XCTAssertEqual(report.state, .synced)
        XCTAssertFalse(store.page(id: good1.id)!.dirty)
        XCTAssertFalse(store.page(id: good2.id)!.dirty)
        let b = store.page(id: bad.id)!
        XCTAssertFalse(b.dirty)
        XCTAssertEqual(b.syncError, "title too long")
    }

    func testPullPaginates() async {
        for i in 0..<5 { _ = server.seed(Page(title: "s\(i)")) }
        server.pullPageSize = 2
        let report = await engine.sync()
        XCTAssertEqual(report.pulled, 5)
        XCTAssertEqual(server.pullSince, [0, 2, 4])
        XCTAssertEqual(store.cursor, 5)
        XCTAssertEqual(store.pageCount(), 5)
    }

    func testConcurrentSyncRequestsCoalesce() async {
        let p = store.createPage(title: "p")
        let store = self.store!
        let engine = self.engine!
        let gate = Box(true)
        server.duringPush = { _ in
            if gate.value {
                gate.value = false
                // a second trigger arrives while the first sync is running
                let r = await engine.sync()
                XCTAssertEqual(r.state, .syncing)
                store.setContent(id: p.id, "typed during the sync")
            }
        }
        let r = await engine.sync()
        XCTAssertEqual(r.state, .synced)
        // The follow-up pass picked up the late edit (push 2 carries it).
        XCTAssertEqual(server.pushes.count, 2)
        XCTAssertEqual(server.pages[p.id]?.content, "typed during the sync")
        XCTAssertFalse(store.page(id: p.id)!.dirty)
    }
}
