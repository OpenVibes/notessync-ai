import AppKit
import SwiftUI
import NotesSyncCore

/// Development aid: `NOTESSYNC_SELFTEST=1` drives the real editor (real text views in the real
/// window) through typing, Return, Backspace, Markdown shortcuts, the slash menu and formatting, and
/// checks what ends up in the local database. Prints PASS/FAIL lines and exits non-zero on failure.
enum SelfTest {
    static var isActive: Bool { ProcessInfo.processInfo.environment["NOTESSYNC_SELFTEST"] != nil }

    /// `NOTESSYNC_SELFTEST=live` + `NOTESSYNC_LIVE_URL=http://host:8800` runs the whole app model against a real server.
    static var isLive: Bool { ProcessInfo.processInfo.environment["NOTESSYNC_SELFTEST"] == "live" }

    @MainActor
    static func makeModel() -> AppModel {
        let store = try! LocalStore.inMemory()
        if isLive { return AppModel(store: store, tokens: InMemoryTokenStore()) }
        let model = AppModel(store: store, tokens: InMemoryTokenStore(AuthTokens(access: "demo", refresh: "demo")))
        model.installDemoSession(username: "selftest")
        return model
    }

    @MainActor
    static func schedule(_ model: AppModel) {
        Task { @MainActor in
            var failures = 0
            func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
                print("\(ok ? "PASS" : "FAIL") \(name)\(ok ? "" : "  " + detail())")
                if !ok { failures += 1 }
            }
            @MainActor func settle(_ ms: Int = 200) async {
                try? await Task.sleep(for: .milliseconds(60))
                // wait until every pending focus move has been applied and held keystrokes replayed
                var waited = 0
                while (model.editor.pendingFocus != nil || !model.editor.typeAhead.isEmpty), waited < 3000 {
                    try? await Task.sleep(for: .milliseconds(25)); waited += 25
                }
                try? await Task.sleep(for: .milliseconds(max(0, ms - 140)))
            }
            @MainActor func firstResponder() -> BlockNSTextView? {
                // The window may not be key when the app was started from a script; use the app's own window.
                let w = NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain }
                return w?.firstResponder as? BlockNSTextView
            }
            @MainActor func stored(_ id: String) -> String { model.store.page(id: id)?.page.content ?? "<missing>" }
            @MainActor func type(_ s: String) {
                guard let tv = firstResponder() else { return }
                for ch in s {
                    tv.insertText(String(ch), replacementRange: tv.selectedRange())
                }
            }
            @MainActor func command(_ sel: Selector) { firstResponder()?.doCommand(by: sel) }

            setvbuf(stdout, nil, _IOLBF, 0)
            await settle(1200)
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first { $0.isVisible && $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
            await settle(300)
            if isLive { await runLive(model); return }
            model.newPage()
            await settle(600)
            guard let pageID = model.currentPageID else { print("FAIL no page"); NSApp.terminate(nil); return }

            // Title
            check("title focused after New page", firstResponder()?.isTitle == true)
            type("Self test")
            await settle()
            check("title saved", model.store.page(id: pageID)?.page.title == "Self test", model.store.page(id: pageID)?.page.title ?? "")
            command(#selector(NSResponder.insertNewline(_:)))
            await settle()
            check("Return in title focuses first block", firstResponder()?.isTitle == false && firstResponder()?.blockID == model.editor.blocks.first?.id)

            // Heading shortcut, Return, list continuation, ending the list
            type("# ")
            await settle()
            check("'# ' converts to heading", model.editor.blocks.first?.kind == .heading(1), "\(model.editor.blocks)")
            type("Shopping")
            command(#selector(NSResponder.insertNewline(_:)))
            await settle()
            check("Return after heading makes paragraph", model.editor.blocks.count >= 2 && model.editor.blocks[safe: 1]?.kind == .paragraph)
            var waited = 0
            while firstResponder()?.blockID != model.editor.blocks[safe: 1]?.id, waited < 4000 { await settle(50); waited += 50 }
            print("note: focus took \(waited + 200) ms; pendingFocus=\(String(describing: model.editor.pendingFocus))")
            check("focus moved to the new block", firstResponder()?.blockID == model.editor.blocks[safe: 1]?.id)
            type("- ")
            await settle()
            check("'- ' converts to bullet", model.editor.blocks[safe: 1]?.kind == .bullet)
            type("milk")
            command(#selector(NSResponder.insertNewline(_:)))
            await settle()
            type("eggs")
            command(#selector(NSResponder.insertNewline(_:)))
            await settle()
            check("Return continues the list", model.editor.blocks[safe: 3]?.kind == .bullet && model.editor.blocks[safe: 3]?.text == "")
            command(#selector(NSResponder.insertNewline(_:)))
            await settle()
            check("Return on empty item ends the list", model.editor.blocks[safe: 3]?.kind == .paragraph, "\(String(describing: model.editor.blocks[safe: 3]?.kind))")
            check("saved so far", stored(pageID) == "# Shopping\n\n- milk\n- eggs\n", stored(pageID).debugDescription)

            // Tab / Shift-Tab on a list item: go up to "eggs" and indent it
            command(#selector(NSResponder.moveUp(_:)))
            await settle()
            check("Up arrow on first line moves to previous block", firstResponder()?.blockID == model.editor.blocks[safe: 2]?.id, "\(String(describing: firstResponder()?.blockID))")
            command(#selector(NSResponder.insertTab(_:)))
            await settle()
            check("Tab indents list item", model.editor.blocks[safe: 2]?.indent == 1)
            check("indent saved with 2 spaces", stored(pageID) == "# Shopping\n\n- milk\n  - eggs\n", stored(pageID).debugDescription)
            command(#selector(NSResponder.insertBacktab(_:)))
            await settle()
            check("Shift-Tab outdents", model.editor.blocks[safe: 2]?.indent == 0)

            // Backspace at start of a block merges into previous
            command(#selector(NSResponder.moveToBeginningOfLine(_:)))
            command(#selector(NSResponder.deleteBackward(_:)))
            await settle()
            check("Backspace at start of a list item turns it into a paragraph", model.editor.blocks[safe: 2]?.kind == .paragraph, "\(String(describing: model.editor.blocks[safe: 2]?.kind))")
            command(#selector(NSResponder.deleteBackward(_:)))
            await settle()
            check("Backspace at start of paragraph merges into previous", model.editor.blocks[safe: 1]?.text == "milkeggs", "\(model.editor.blocks.map(\.text))")

            // Bold with the Format-menu action, via the real selection
            if let tv = firstResponder() {
                tv.setSelectedRange(NSRange(location: 0, length: 4))
                tv.toggleBold(nil)
            }
            await settle()
            check("toggleBold wraps the selection", model.editor.blocks[safe: 1]?.text == "**milk**eggs", model.editor.blocks[safe: 1]?.text ?? "")
            check("bold saved", stored(pageID) == "# Shopping\n\n- **milk**eggs\n", stored(pageID).debugDescription)
            if let tv = firstResponder() { tv.setSelectedRange(NSRange(location: 2, length: 4)); tv.toggleBold(nil) }
            await settle()
            check("toggleBold again unwraps", model.editor.blocks[safe: 1]?.text == "milkeggs", model.editor.blocks[safe: 1]?.text ?? "")

            // Slash menu: new paragraph at the end, type /todo, Return
            if let last = model.editor.blocks.last { model.editor.focus(EditorCaret(index: model.editor.blocks.count - 1, offset: 0)); _ = last }
            await settle()
            type("/todo")
            await settle()
            check("slash menu opens on '/'", model.editor.slash != nil && model.editor.slash?.items.first?.id == "todo", "\(String(describing: model.editor.slash))")
            command(#selector(NSResponder.insertNewline(_:)))
            await settle()
            check("slash menu converts block", model.editor.blocks.last(where: { $0.kind != .paragraph || !$0.text.isEmpty })?.kind == .todo(checked: false), "\(model.editor.blocks.map(\.kind))")
            check("slash text removed", !model.editor.blocks.contains { $0.text.contains("/todo") })
            type("pay rent")
            await settle()

            // Toggle the checkbox
            if let i = model.editor.blocks.firstIndex(where: { $0.kind == .todo(checked: false) }) {
                model.editor.toggleTodo(model.editor.blocks[i].id)
            }
            await settle()
            check("to-do toggled and saved", stored(pageID).hasSuffix("- [x] pay rent\n"), stored(pageID).debugDescription)

            // Typing a divider
            command(#selector(NSResponder.insertNewline(_:)))
            await settle()
            command(#selector(NSResponder.insertNewline(_:)))   // ends the to-do list
            await settle()
            type("---")
            await settle()
            check("'---' makes a divider", model.editor.blocks.contains { $0.kind == .divider }, "\(model.editor.blocks.map { "\($0.kind):\($0.text)" }) focus=\(String(describing: firstResponder()?.blockID))")
            type("after")
            await settle()
            check("content round-trips", Markdown.serialize(Markdown.parse(stored(pageID))) == stored(pageID))

            // Undo a structural change
            let before = model.editor.blocks.count
            command(#selector(NSResponder.insertNewline(_:)))
            await settle()
            model.editor.undoManager.undo()
            await settle()
            check("undo restores block structure", model.editor.blocks.count == before, "\(model.editor.blocks.count) vs \(before)")

            // Multi-line paste turns Markdown into blocks
            model.editor.focus(EditorCaret(index: model.editor.blocks.count - 1, offset: 0))
            await settle()
            if let tv = firstResponder() {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("## Pasted\n\n- a\n- b\n", forType: .string)
                tv.paste(nil)
            }
            await settle()
            check("multi-line paste becomes blocks", model.editor.blocks.contains { $0.kind == .heading(2) && $0.text == "Pasted" } && model.editor.blocks.filter { $0.kind == .bullet }.count >= 3, "\(model.editor.blocks.map(\.kind))")

            // Autosave marked the page dirty and bumped the version
            let lp = model.store.page(id: pageID)!
            check("page is dirty with a bumped local_version", lp.dirty && lp.localVersion > 5, "v\(lp.localVersion)")

            print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
            fflush(stdout)
            exit(failures == 0 ? 0 : 1)
        }
    }

    @MainActor
    private static func runLive(_ model: AppModel) async {
        func wait(_ seconds: Double, until cond: () -> Bool) async {
            var t = 0.0
            while t < seconds, !cond() { try? await Task.sleep(for: .milliseconds(200)); t += 0.2 }
        }
        guard let raw = ProcessInfo.processInfo.environment["NOTESSYNC_LIVE_URL"] else { print("FAIL NOTESSYNC_LIVE_URL missing"); exit(1) }
        let user = "devtest_mac_" + String(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(10))
        let password = UUID().uuidString + "Aa1!"
        var ok = true
        func c(_ name: String, _ cond: Bool, _ detail: @autoclosure () -> String = "") {
            print("\(cond ? "PASS" : "FAIL") \(name)\(cond ? "" : "  " + detail())")
            if !cond { ok = false }
        }
        do {
            try await model.authenticate(serverURL: raw, username: user, password: password, register: true)
        } catch {
            print("SKIP could not register: \(error.localizedDescription)")
            exit(0)
        }
        c("logged in", model.isLoggedIn && model.knownUsername == user)
        c("tokens stored", model.tokens.load() != nil)
        await wait(10) { model.syncStatus.state == .synced && model.syncStatus.lastSync != nil }
        c("first sync done", model.syncStatus.state == .synced && model.syncStatus.lastSync != nil, "\(model.syncStatus)")

        // Create and write a page through the UI model, then let autosync (debounced 2 s) push it.
        let id = model.newPage(title: "Live from the app")
        model.editor.userChangedText(model.editor.blocks[0].id, text: "Written offline-first, synced in the background.", selection: NSRange(location: 3, length: 0))
        await wait(12) { model.store.page(id: id)?.dirty == false && model.store.page(id: id)?.page.rev ?? 0 >= 1 }
        let lp = model.store.page(id: id)
        c("autosync pushed the page", lp?.dirty == false && (lp?.page.rev ?? 0) >= 1, "\(String(describing: lp))")
        await wait(10) { model.syncStatus.pending == 0 && model.syncStatus.state == .synced }
        c("status line says synced, nothing pending", model.syncStatus.pending == 0 && model.syncStatus.state == .synced, "\(model.syncStatus)")

        // A second client logs in and sees it.
        let other = APIClient(baseURL: APIClient.normalizeServerURL(raw)!, tokens: InMemoryTokenStore())
        do { _ = try await other.login(username: user, password: password, deviceName: "devtest other") } catch { print("note: other login failed: \(error)") }
        var pulled: PullResponse?
        do { pulled = try await other.pull(since: 0, limit: 100) } catch { print("note: other pull failed: \(error)") }
        c("another client pulls the page", pulled?.pages.contains { $0.id == id && $0.title == "Live from the app" && $0.content.contains("Written offline-first") } == true)

        // Server-side edit shows up on this Mac after a sync.
        if var remote = pulled?.pages.first(where: { $0.id == id }) {
            remote.content = "Edited elsewhere.\n"
            let change = PushChange(LocalPage(page: remote, baseRev: remote.rev, dirty: true))
            do { _ = try await other.push(deviceId: Page.newID(), changes: [change]) } catch { print("note: other push failed: \(error)") }
            model.syncNow()
            await wait(10) { model.store.page(id: id)?.page.content == "Edited elsewhere.\n" }
            c("remote edit pulled into the open page", model.store.page(id: id)?.page.content == "Edited elsewhere.\n")
            await wait(3) { model.editor.blocks.first?.text == "Edited elsewhere." }
            c("open editor reloaded the remote edit", model.editor.blocks.first?.text == "Edited elsewhere.", "\(model.editor.blocks.map(\.text))")
        }

        // AI through the app model.
        model.ai.scope = .page
        model.ai.send("What does this page say?")
        await wait(120) { !model.ai.isBusy }
        let last = model.ai.messages.last
        c("AI answered or failed with a clear reason", last?.role == .assistant && (last?.failure != nil || !(last?.text.isEmpty ?? true)), "\(String(describing: last))")
        print("live: AI -> \(last?.failure?.message ?? "answer with \(last?.sources.count ?? 0) sources")")

        // Log out wipes the Mac.
        await model.logout()
        c("log out wipes local data and tokens", model.store.pageCount() == 0 && model.tokens.load() == nil && !model.isLoggedIn)
        print(ok ? "ALL PASSED" : "SOME FAILED")
        fflush(stdout)
        exit(ok ? 0 : 1)
    }
}
