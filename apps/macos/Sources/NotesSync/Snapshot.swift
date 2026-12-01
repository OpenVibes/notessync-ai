import AppKit
import SwiftUI
import NotesSyncCore

/// Development aid. `NOTESSYNC_SNAPSHOT=/path/shot.png` starts the app on a throw-away database filled
/// with sample pages, saves a picture of the main window and quits. It draws the app's own window,
/// so it needs no screen-recording permission.
///
/// `NOTESSYNC_SNAPSHOT_SCENE` picks what to show: `page` (default), `ai`, `switcher`, `trash`,
/// `login`, `slash`, `mobile` (narrow window).
enum Snapshot {
    static var path: String? { ProcessInfo.processInfo.environment["NOTESSYNC_SNAPSHOT"] }
    static var isActive: Bool { path != nil }
    static var scene: String { ProcessInfo.processInfo.environment["NOTESSYNC_SNAPSHOT_SCENE"] ?? "page" }

    @MainActor
    static func makeModel() -> AppModel {
        let store = try! LocalStore.inMemory()
        let model = AppModel(store: store, tokens: InMemoryTokenStore(AuthTokens(access: "demo", refresh: "demo")))
        seed(store)
        model.installDemoSession(username: "alice")
        return model
    }

    @MainActor
    static func schedule(_ model: AppModel) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(900))
            model.refreshTree()
            let target = model.tree.pages.values.first { $0.page.title == "Getting started" }
            if scene == "trash" {
                if let t = model.tree.pages.values.first(where: { $0.page.title == "Old draft" }) { model.moveToTrash(t.id) }
                model.select(.trash)
            } else if let target {
                model.open(target.id)
            }
            if scene == "ai" {
                model.showInspector = true
                model.ai.messages = [
                    .init(role: .user, text: "What are the open tasks in my project notes?", scopeLabel: "All notes"),
                    .init(role: .assistant, text: "You have **two open tasks**:\n\n1. Ship the sync server [1]\n2. Write the macOS README [2]\n\nThe Android build is already marked done [1].",
                          sources: [AskSource(pageId: target?.id ?? "", title: "Getting started", headingPath: ["Tasks"], snippet: "Ship v1, write docs"),
                                    AskSource(pageId: target?.id ?? "", title: "NotesSync AI", headingPath: [], snippet: "macOS app: README pending")], model: "qwen2.5:7b"),
                ]
                model.ai.related = [
                    SearchResult(pageId: model.tree.pages.values.first { $0.page.title == "Weekly sync" }?.id ?? "", title: "Weekly sync", headingPath: ["Decisions"]),
                    SearchResult(pageId: model.tree.pages.values.first { $0.page.title == "Roadmap" }?.id ?? "", title: "Roadmap", headingPath: []),
                ]
                model.ai.relatedState = .loaded
            }
            if scene == "switcher" { model.showQuickSwitcher = true }
            if scene == "settings" || scene == "settings-ai" {
                // Settings lives in its own scene; show the same view in a plain window to photograph it.
                let host = NSHostingController(rootView: SettingsView().environment(model).tint(Theme.accent))
                let w = NSWindow(contentViewController: host)
                w.setContentSize(NSSize(width: 600, height: 560))
                w.title = "Settings"
                w.makeKeyAndOrderFront(nil)
                try? await Task.sleep(for: .milliseconds(1200))
                if scene == "settings-ai", let tabs = findTabView(w.contentView!) { tabs.selectTabViewItem(at: 1) }
                try? await Task.sleep(for: .milliseconds(1200))
                capture(w)
                NSApp.terminate(nil)
                return
            }
            if scene == "login" { model.debugLogOut() }
            try? await Task.sleep(for: .milliseconds(1800))
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) ?? NSApp.windows.first else { NSApp.terminate(nil); return }
            let size = scene == "mobile" ? NSSize(width: 900, height: 700) : (scene == "tall" ? NSSize(width: 1280, height: 1700) : NSSize(width: 1280, height: 820))
            window.setContentSize(size)
            window.center()
            try? await Task.sleep(for: .milliseconds(1200))
            capture(window)
            if let sheet = window.sheets.first, let view = sheet.contentView, let path, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path.replacingOccurrences(of: ".png", with: "-sheet.png")))
            }
            NSApp.terminate(nil)
        }
    }

    @MainActor
    private static func findTabView(_ v: NSView) -> NSTabView? {
        if let t = v as? NSTabView { return t }
        for sub in v.subviews { if let t = findTabView(sub) { return t } }
        return nil
    }

    @MainActor
    private static func capture(_ window: NSWindow) {
        guard let path, let view = window.contentView?.superview ?? window.contentView else { return }
        let bounds = view.bounds
        guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        view.cacheDisplay(in: bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    private static func seed(_ store: LocalStore) {
        let now = Timestamp.now
        func page(_ title: String, icon: String?, parent: String? = nil, content: String = "", fav: Bool = false, order: Double, synced: Bool = true) -> String {
            let id = Page.newID()
            var p = Page(id: id, parentId: parent, title: title, icon: icon, content: content, sortOrder: order, isFavorite: fav, createdAt: now, updatedAt: now, rev: 1, seq: Int(order))
            p.updatedAt = Timestamp(millis: now.millis - Int64(order) * 60_000)
            store.applyPulled([p], cursor: Int(order))
            if !synced { store.update(id: id) { $0.content += "" ; $0.title += " " ; $0.title.removeLast() } ; store.setContent(id: id, content + "\n") }
            return id
        }
        let projects = page("Projects", icon: "🚀", content: "# Projects\n\nEverything in flight.\n", order: 2)
        let nsa = page("NotesSync AI", icon: "🧠", parent: projects, content: "# NotesSync AI\n\n- [x] Android app\n- [ ] macOS app\n- [ ] Write the README\n", order: 3)
        _ = page("Website redesign", icon: "🎨", parent: projects, content: "New homepage.\n", order: 4)
        let meetings = page("Meeting notes", icon: "📅", order: 5)
        _ = page("Weekly sync", icon: "🗓", parent: meetings, content: "## Decisions\n\n- Ship v0.1 this week\n", order: 6)
        _ = page("Reading list", icon: "📚", content: "- *Designing Data-Intensive Applications*\n- *The Pragmatic Programmer*\n", fav: true, order: 7)
        _ = page("Recipes", icon: "🍝", order: 8)
        let roadmap = page("Roadmap", icon: "🧭", content: "# Roadmap\n\nQ1: sync. Q2: AI.\n", order: 9)
        _ = page("Roadmap (conflict copy)", icon: "🧭", content: "# Roadmap\n\nQ1: sync. Q3: AI.\n", order: 10)
        _ = page("Old draft", icon: "🗑", content: "scratch\n", order: 11)
        _ = roadmap

        let id = Page.newID()
        let content = """
        Welcome to **NotesSync AI**: notes that work offline, sync to your own server, and can be searched and edited by AI. Type `/` for commands, or select text and press ⌘B, ⌘I or ⌘K.

        ## What you can write

        - Plain paragraphs with **bold**, *italic*, ~~strike~~ and `inline code`
        - Lists that nest
          - like this one
            - and this one
        - A [link to the project page](page://\(nsa)) and a [web link](https://example.com)

        ### Tasks

        - [x] Install the app
        - [x] Log in to your server
        - [ ] Create a personal API token for Claude
        - [ ] Try ⌘K to jump between pages

        1. Numbered items renumber themselves
        2. Even after you move them
           1. and nest

        > Calm tools are the ones you forget you are using.

        > [!TIP]
        > Drag pages in the sidebar to reorder or nest them.

        ```swift
        let notes = Notes(offlineFirst: true)
        notes.sync()
        ```

        ---

        Select any text and use the sparkles button to summarize, improve or translate it.

        """
        let p = Page(id: id, title: "Getting started", icon: "👋", content: content, sortOrder: 1, isFavorite: true, createdAt: now, updatedAt: now, rev: 1, seq: 1)
        store.applyPulled([p], cursor: 20)
        store.setValue(id, for: "last_page")
        store.username = "alice"
        store.serverURL = "http://my-server:8800"
        // One page waiting to sync, so the sidebar shows a pending count.
        store.setContent(id: nsa, "# NotesSync AI\n\n- [x] Android app\n- [ ] macOS app\n- [ ] Write the README\n- [ ] Ship v0.1\n")
    }
}
