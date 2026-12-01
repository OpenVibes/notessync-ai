import XCTest
@testable import NotesSyncCore

/// End-to-end against a real server. Skipped unless `NOTESSYNC_LIVE_URL` is set, e.g.
/// `NOTESSYNC_LIVE_URL=http://<server>:8800 swift test --filter LiveServerTests`.
/// Registers a throw-away user whose name starts with `devtest_mac_` (random password, never printed).
final class LiveServerTests: XCTestCase {
    var url: URL!

    override func setUpWithError() throws {
        guard let raw = ProcessInfo.processInfo.environment["NOTESSYNC_LIVE_URL"], let u = APIClient.normalizeServerURL(raw) else {
            throw XCTSkip("NOTESSYNC_LIVE_URL not set")
        }
        url = u
    }

    struct Device {
        let store: LocalStore
        let tokens: InMemoryTokenStore
        let api: APIClient
        let engine: SyncEngine
    }

    func makeDevice() throws -> Device {
        let store = try LocalStore.inMemory()
        let tokens = InMemoryTokenStore()
        let api = APIClient(baseURL: url, tokens: tokens)
        return Device(store: store, tokens: tokens, api: api, engine: SyncEngine(store: store, api: api))
    }

    func testTwoDevicesEndToEnd() async throws {
        let suffix = String(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(10))
        let username = "devtest_mac_\(suffix)"
        let password = UUID().uuidString + "Aa1!"

        let a = try makeDevice()
        let b = try makeDevice()

        // Register on A (may be closed on a server that already has users: then fall back to the error).
        do {
            _ = try await a.api.register(username: username, password: password, deviceName: "devtest A")
        } catch let e as APIError where e.code == "registration_closed" {
            throw XCTSkip("server has registration closed")
        }
        _ = try await b.api.login(username: username, password: password, deviceName: "devtest B")
        let me = try await a.api.me()
        XCTAssertEqual(me.username, username)

        // Device A: create a page tree offline, then sync.
        let root = a.store.createPage(title: "Live root", icon: "🧪", content: "# Live\n\n- [ ] one\n- two\n  - nested\n\n1. a\n2. b\n")
        let child = a.store.createPage(parentId: root.id, title: "Child", content: "Hello **world**\n")
        let r1 = await a.engine.sync()
        XCTAssertEqual(r1.state, .synced)
        XCTAssertEqual(r1.applied, 2)
        XCTAssertEqual(a.store.pendingCount(), 0)
        XCTAssertEqual(a.store.page(id: root.id)?.page.rev, 1)

        // Device B pulls them (content byte-identical, hierarchy intact).
        let r2 = await b.engine.sync()
        XCTAssertEqual(r2.state, .synced)
        XCTAssertEqual(b.store.page(id: root.id)?.page.content, a.store.page(id: root.id)?.page.content)
        XCTAssertEqual(b.store.page(id: child.id)?.page.parentId, root.id)
        XCTAssertEqual(b.store.page(id: root.id)?.page.icon, "🧪")
        XCTAssertEqual(b.store.cursor, a.store.cursor)

        // Round-trip through our Markdown model on the pulled content.
        let pulled = b.store.page(id: root.id)!.page.content
        XCTAssertEqual(Markdown.serialize(Markdown.parse(pulled)), pulled)

        // B edits offline (no sync), A edits a different part, then both sync: server merges.
        b.store.setContent(id: root.id, "# Live\n\n- [ ] one\n- two\n  - nested\n\n1. a\n2. b\n\nAdded on B.\n")
        a.store.setContent(id: root.id, "Intro from A.\n\n# Live\n\n- [ ] one\n- two\n  - nested\n\n1. a\n2. b\n")
        _ = await a.engine.sync()
        let rb = await b.engine.sync()
        XCTAssertEqual(rb.state, .synced)
        XCTAssertEqual(rb.merged + rb.conflicts, 1, "B was behind: merged (or conflict copy), got \(rb)")
        let merged = b.store.page(id: root.id)!.page.content
        XCTAssertTrue(merged.contains("Intro from A.") && merged.contains("Added on B."), "merge lost an edit: \(merged)")
        XCTAssertFalse(b.store.page(id: root.id)!.dirty)
        _ = await a.engine.sync()
        XCTAssertEqual(a.store.page(id: root.id)?.page.content, b.store.page(id: root.id)?.page.content)

        // Conflicting edits to the same line produce a conflict copy on both sides.
        a.store.setContent(id: child.id, "Hello from A\n")
        b.store.setContent(id: child.id, "Hello from B\n")
        _ = await a.engine.sync()
        let rc = await b.engine.sync()
        XCTAssertEqual(rc.state, .synced)
        print("live: overlapping edit -> \(rc.conflicts == 1 ? "conflict copy" : "merged")")
        if rc.conflicts == 1 {
            XCTAssertEqual(b.store.conflictCount(), 1)
            _ = await a.engine.sync()
            XCTAssertEqual(a.store.conflictCount(), 1, "the other device receives the conflict copy too")
            let copy = a.store.allPages().first { $0.page.isConflictCopy }
            XCTAssertEqual(copy?.page.parentId, root.id)
            XCTAssertTrue(copy?.page.title.hasSuffix("(conflict copy)") ?? false)
        } else {
            XCTAssertEqual(rc.merged, 1, "overlapping edit should be a conflict or a merge, got \(rc)")
        }

        // Trash on A syncs to B; restore comes back.
        a.store.trash(id: child.id)
        _ = await a.engine.sync()
        _ = await b.engine.sync()
        XCTAssertNotNil(b.store.page(id: child.id)?.page.deletedAt)
        b.store.restore(id: child.id)
        _ = await b.engine.sync()
        _ = await a.engine.sync()
        XCTAssertNil(a.store.page(id: child.id)?.page.deletedAt)

        // Move / reorder / favorite.
        let second = a.store.createPage(title: "Second")
        XCTAssertTrue(a.store.move(id: second.id, toParent: nil, before: root.id))
        a.store.setFavorite(id: second.id, true)
        _ = await a.engine.sync()
        _ = await b.engine.sync()
        let bs = b.store.page(id: second.id)!
        XCTAssertTrue(bs.page.isFavorite)
        XCTAssertLessThan(bs.page.sortOrder, b.store.page(id: root.id)!.page.sortOrder)

        // Search, related, AI status (these need the index/Ollama: only assert when reachable).
        let status = try? await a.api.aiStatus()
        print("live: ai status reachable=\(status != nil) llm=\(status?.llm?.ready ?? false) embeddings=\(status?.embeddings?.ready ?? false)")
        try? await Task.sleep(for: .seconds(4))  // server indexes ~2 s after a change
        let found = try await a.api.search("nested", mode: "keyword", limit: 5)
        XCTAssertTrue(found.results.contains { $0.pageId == root.id }, "keyword search should find the page")
        if status?.llm?.ready == true {
            do {
                let asked = try await a.api.ask(question: "What does the Live page list under the numbered items?", pageId: root.id)
                XCTAssertFalse(asked.answer.isEmpty)
                print("live: ask answered with \(asked.sources.count) sources")
                let rel = try await a.api.related(pageId: root.id, limit: 3)
                print("live: related pages \(rel.count)")
                let t = try await a.api.transform(action: .fixGrammar, text: "this are a test", instruction: nil, pageId: nil)
                XCTAssertFalse(t.result.isEmpty)
            } catch { XCTFail("transform failed: \(error)") }
        }

        // Personal API tokens.
        let tok = try await a.api.createToken(name: "devtest token")
        XCTAssertTrue(tok.token.hasPrefix("nsk_"))
        let listed = try await a.api.listTokens()
        XCTAssertTrue(listed.contains { $0.id == tok.id })
        try await a.api.deleteToken(id: tok.id)
        let after = try await a.api.listTokens()
        XCTAssertFalse(after.contains { $0.id == tok.id })

        // Refresh-token rotation works against the real server: force an expiry by corrupting the access token.
        let saved = a.tokens.load()!
        a.tokens.save(AuthTokens(access: "not-a-jwt", refresh: saved.refresh))
        let again = try await a.api.me()
        XCTAssertEqual(again.username, username)
        XCTAssertNotEqual(a.tokens.load()?.refresh, saved.refresh, "refresh token must rotate")

        // Delete forever on A (purge) reaches B.
        a.store.trash(id: second.id)
        a.store.purge(id: second.id)
        _ = await a.engine.sync()
        XCTAssertNil(a.store.page(id: second.id))
        _ = await b.engine.sync()
        XCTAssertNil(b.store.page(id: second.id), "tombstone removes the page on the other device")

        await a.api.logout()
    }
}
