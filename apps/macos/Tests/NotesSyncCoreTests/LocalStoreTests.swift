import XCTest
@testable import NotesSyncCore

final class LocalStoreTests: XCTestCase {
    func makeStore() throws -> LocalStore { try LocalStore.inMemory() }

    func testCreateAndEditBumpsVersionAndDirty() throws {
        let s = try makeStore()
        let p = s.createPage(title: "A", content: "hello")
        XCTAssertEqual(p.baseRev, 0)
        XCTAssertTrue(p.dirty)
        XCTAssertEqual(p.localVersion, 1)
        let e = s.setContent(id: p.id, "hello world")!
        XCTAssertEqual(e.localVersion, 2)
        XCTAssertEqual(s.page(id: p.id)?.page.content, "hello world")
        // no-op edit changes nothing
        XCTAssertEqual(s.setContent(id: p.id, "hello world")?.localVersion, 2)
        XCTAssertEqual(s.pendingCount(), 1)
    }

    func testSortOrderAppendsAndMoves() throws {
        let s = try makeStore()
        let a = s.createPage(title: "a"), b = s.createPage(title: "b"), c = s.createPage(title: "c")
        XCTAssertEqual([a, b, c].map(\.page.sortOrder), [1024, 2048, 3072])
        XCTAssertTrue(s.move(id: c.id, toParent: nil, before: b.id))
        XCTAssertEqual(s.page(id: c.id)?.page.sortOrder, 1536)
        let tree = PageTree(s.allPages())
        XCTAssertEqual(tree.roots().map(\.page.title), ["a", "c", "b"])
        XCTAssertTrue(s.move(id: b.id, toParent: nil, before: a.id))
        XCTAssertEqual(PageTree(s.allPages()).roots().map(\.page.title), ["b", "a", "c"])
    }

    func testNestingAndCycleRefusal() throws {
        let s = try makeStore()
        let a = s.createPage(title: "a")
        let b = s.createPage(parentId: a.id, title: "b")
        let c = s.createPage(parentId: b.id, title: "c")
        XCTAssertFalse(s.move(id: a.id, toParent: c.id), "a page cannot move below its own descendant")
        XCTAssertFalse(s.move(id: a.id, toParent: a.id))
        XCTAssertTrue(s.move(id: c.id, toParent: a.id))
        XCTAssertEqual(s.page(id: c.id)?.page.parentId, a.id)
        let tree = PageTree(s.allPages())
        XCTAssertEqual(tree.children(of: a.id).map(\.page.title), ["b", "c"])
        XCTAssertEqual(tree.ancestors(of: c.id).map(\.page.title), ["a"])
    }

    func testTrashRestoreAndHiddenSubtree() throws {
        let s = try makeStore()
        let a = s.createPage(title: "a")
        let b = s.createPage(parentId: a.id, title: "b")
        s.trash(id: a.id)
        var tree = PageTree(s.allPages())
        XCTAssertFalse(tree.isLive(a.id))
        XCTAssertFalse(tree.isLive(b.id), "children hide with their trashed parent")
        XCTAssertEqual(tree.trashRoots().map(\.page.title), ["a"])
        XCTAssertTrue(tree.roots().isEmpty)
        // restoring the child while the parent is still trashed moves it to the top level
        s.restore(id: b.id)
        XCTAssertNil(s.page(id: b.id)?.page.parentId)
        s.restore(id: a.id)
        tree = PageTree(s.allPages())
        XCTAssertEqual(Set(tree.roots().map(\.page.title)), ["a", "b"])
        XCTAssertTrue(tree.isLive(a.id) && tree.isLive(b.id))
    }

    func testPurgeNeverSyncedDeletesAtOnce() throws {
        let s = try makeStore()
        let a = s.createPage(title: "a")
        let b = s.createPage(parentId: a.id, title: "b")
        s.purge(id: a.id)
        XCTAssertNil(s.page(id: a.id))
        XCTAssertNil(s.page(id: b.id))
        XCTAssertEqual(s.pendingCount(), 0)
    }

    func testPurgeSyncedPageMarksTombstone() throws {
        let s = try makeStore()
        var page = Page(title: "secret", content: "text", rev: 2, seq: 5)
        page.updatedAt = .now
        s.applyPulled([page], cursor: 5)
        s.purge(id: page.id)
        let lp = s.page(id: page.id)!
        XCTAssertTrue(lp.page.purged)
        XCTAssertTrue(lp.dirty)
        XCTAssertEqual(lp.page.content, "")
        XCTAssertFalse(PageTree(s.allPages()).isLive(page.id))
    }

    func testDuplicateCopiesSubtree() throws {
        let s = try makeStore()
        let a = s.createPage(title: "a", content: "x")
        s.createPage(parentId: a.id, title: "kid", content: "y")
        let copy = s.duplicate(id: a.id)!
        XCTAssertEqual(copy.page.title, "a (copy)")
        let tree = PageTree(s.allPages())
        XCTAssertEqual(tree.children(of: copy.id).map(\.page.title), ["kid"])
        XCTAssertEqual(tree.roots().count, 2)
    }

    // MARK: search

    func testFullTextSearch() throws {
        let s = try makeStore()
        let a = s.createPage(title: "Trip to Lisbon", content: "Book the flights and the hotel near the Alfama district.")
        let b = s.createPage(title: "Groceries", content: "milk, eggs, café au lait")
        s.createPage(title: "Misc", content: "nothing about travel here")
        XCTAssertEqual(s.search("flights").map(\.pageId), [a.id])
        XCTAssertTrue(s.search("flights").first?.snippet.contains("<mark>flights</mark>") ?? false)
        XCTAssertEqual(s.search("lisb").map(\.pageId), [a.id], "prefix and title matches")
        XCTAssertEqual(s.search("cafe").map(\.pageId), [b.id], "diacritics are folded")
        XCTAssertEqual(s.search("hotel alfama").map(\.pageId), [a.id], "all words must match")
        XCTAssertTrue(s.search("zzzz").isEmpty)
        XCTAssertTrue(s.search("\"(*").isEmpty || true)  // must not crash on odd syntax
        // edits update the index
        s.setContent(id: a.id, "Only the museum now.")
        XCTAssertTrue(s.search("flights").isEmpty)
        XCTAssertEqual(s.search("museum").map(\.pageId), [a.id])
        // trashed pages are not found
        s.trash(id: a.id)
        XCTAssertTrue(s.search("museum").isEmpty)
        XCTAssertTrue(s.search("lisbon").isEmpty)
    }

    func testSearchSkipsChildrenOfTrashedPages() throws {
        let s = try makeStore()
        let a = s.createPage(title: "Parent")
        s.createPage(parentId: a.id, title: "Child", content: "unique-word")
        XCTAssertEqual(s.search("unique").count, 1)
        s.trash(id: a.id)
        XCTAssertTrue(s.search("unique").isEmpty)
    }

    func testRecentOrdersByUpdate() throws {
        let s = try makeStore()
        let a = s.createPage(title: "a", createdAt: Timestamp(millis: 1000))
        let b = s.createPage(title: "b", createdAt: Timestamp(millis: 2000))
        s.update(id: a.id, now: Timestamp(millis: 5000)) { $0.title = "a2" }
        XCTAssertEqual(s.recent().map(\.id), [a.id, b.id])
    }

    // MARK: kv & persistence

    func testKeyValueAndDeviceID() throws {
        let s = try makeStore()
        let id = s.deviceId
        XCTAssertEqual(id, s.deviceId)
        XCTAssertEqual(id.count, 36)
        XCTAssertEqual(s.cursor, 0)
        s.cursor = 42
        s.serverURL = "http://x:8800"
        s.username = "me"
        XCTAssertEqual(s.cursor, 42)
        XCTAssertEqual(s.serverURL, "http://x:8800")
        s.username = nil
        XCTAssertNil(s.username)
    }

    func testPersistsAcrossReopenAndWipe() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ns-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("notes.sqlite").path
        var id = ""
        var device = ""
        do {
            let s = try LocalStore(path: path)
            id = s.createPage(title: "persist", content: "me").id
            s.cursor = 7
            device = s.deviceId
        }
        let s2 = try LocalStore(path: path)
        XCTAssertEqual(s2.page(id: id)?.page.title, "persist")
        XCTAssertEqual(s2.cursor, 7)
        XCTAssertEqual(s2.search("persist").count, 1)
        s2.serverURL = "http://h:8800"
        s2.wipe()
        XCTAssertEqual(s2.pageCount(), 0)
        XCTAssertEqual(s2.cursor, 0)
        XCTAssertEqual(s2.deviceId, device, "device id survives log out")
        XCTAssertEqual(s2.serverURL, "http://h:8800")
        XCTAssertTrue(s2.search("persist").isEmpty)
    }

    func testObserversAreNotified() throws {
        let s = try makeStore()
        let exp = expectation(description: "changed")
        exp.assertForOverFulfill = false
        let box = Box<Set<String>>([])
        let token = s.addObserver { change in
            box.value.formUnion(change.pageIDs)
            exp.fulfill()
        }
        let p = s.createPage(title: "x")
        wait(for: [exp], timeout: 1)
        XCTAssertTrue(box.value.contains(p.id))
        token.cancel()
    }

    func testPageTreeOutlineAndFavorites() throws {
        let s = try makeStore()
        let a = s.createPage(title: "Zed")
        let b = s.createPage(parentId: a.id, title: "Kid")
        let c = s.createPage(title: "Alpha")
        s.setFavorite(id: c.id, true)
        s.setFavorite(id: b.id, true)
        let tree = PageTree(s.allPages())
        XCTAssertEqual(tree.favorites().map(\.page.title), ["Alpha", "Kid"])
        XCTAssertEqual(tree.outline(expanded: []).map { "\($0.depth):\($0.page.title):\($0.hasChildren)" }, ["0:Zed:true", "0:Alpha:false"])
        XCTAssertEqual(tree.outline(expanded: [a.id]).map(\.page.title), ["Zed", "Kid", "Alpha"])
    }
}

final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T
    init(_ v: T) { _value = v }
    var value: T {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}
