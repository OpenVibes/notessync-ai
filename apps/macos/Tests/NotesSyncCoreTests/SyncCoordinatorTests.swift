import XCTest
@testable import NotesSyncCore

@MainActor
final class SyncCoordinatorTests: XCTestCase {
    func testEditsAreSyncedOnceAfterTheDebounce() async throws {
        let store = try LocalStore.inMemory()
        let server = FakeServer()
        let c = SyncCoordinator(engine: SyncEngine(store: store, api: server), store: store, debounce: .milliseconds(200), interval: .seconds(3600))
        c.start()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(server.pushes.count, 0, "nothing to push at launch")
        let launchPulls = server.pullSince.count
        XCTAssertGreaterThanOrEqual(launchPulls, 1, "launch syncs")

        let p = store.createPage(title: "typing")
        c.noteLocalEdit()
        store.setContent(id: p.id, "a"); c.noteLocalEdit()
        store.setContent(id: p.id, "ab"); c.noteLocalEdit()
        XCTAssertEqual(c.status.pending, 1)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(server.pushes.count, 0, "still inside the debounce window")
        store.setContent(id: p.id, "abc"); c.noteLocalEdit()  // restarts the window
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(server.pushes.count, 0, "window restarted by the last edit")
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(server.pushes.count, 1, "one push for the whole burst")
        XCTAssertEqual(server.pushes.first?.first?.content, "abc")
        XCTAssertEqual(c.status.pending, 0)
        XCTAssertEqual(c.status.state, .synced)
        XCTAssertNotNil(c.status.lastSync)
        c.stop()
    }

    func testPeriodicTimerAndManualSync() async throws {
        let store = try LocalStore.inMemory()
        let server = FakeServer()
        let c = SyncCoordinator(engine: SyncEngine(store: store, api: server), store: store, debounce: .seconds(60), interval: .milliseconds(250))
        var states: [SyncState] = []
        c.onStatus = { states.append($0.state) }
        c.start()
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertGreaterThanOrEqual(server.pullSince.count, 3, "launch + at least two timer ticks")
        let before = server.pullSince.count
        c.setActive(false)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(server.pullSince.count, before, "the timer is quiet while the app is in the background")
        c.setActive(true)  // coming back syncs at once
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertGreaterThan(server.pullSince.count, before)
        c.stop()
        XCTAssertTrue(states.contains(.syncing) && states.contains(.synced))
    }

    func testOfflineStatusIsReported() async throws {
        let store = try LocalStore.inMemory()
        let server = FakeServer()
        server.failure = .offline("No internet connection.")
        let c = SyncCoordinator(engine: SyncEngine(store: store, api: server), store: store, debounce: .seconds(60), interval: .seconds(3600))
        store.createPage(title: "waiting")
        c.start()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(c.status.state, .offline)
        XCTAssertEqual(c.status.pending, 1)
        c.stop()
    }
}
