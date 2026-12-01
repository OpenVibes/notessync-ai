import AppKit
import SwiftUI
import NotesSyncCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct NotesSyncApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model: AppModel

    init() {
        let m = Snapshot.isActive ? Snapshot.makeModel() : (SelfTest.isActive ? SelfTest.makeModel() : AppModel.live())
        _model = State(initialValue: m)
        if Snapshot.isActive { Snapshot.schedule(m) }
        if SelfTest.isActive { SelfTest.schedule(m) }
    }

    var body: some Scene {
        Window("NotesSync AI", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 880, minHeight: 560)
        }
        .defaultSize(width: 1280, height: 820)
        .windowToolbarStyle(.unified)
        .commands { NotesSyncCommands(model: model) }

        Settings {
            SettingsView()
                .environment(model)
                .tint(Theme.accent)
        }
    }
}

private struct NotesSyncCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Page") { model.newPage() }.keyboardShortcut("n", modifiers: .command)
            Button("New Sub-page") {
                if let id = model.currentPageID { model.newPage(parent: id) }
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(model.currentPageID == nil)
        }
        CommandGroup(after: .toolbar) {
            Button("Ask AI Panel") { model.showInspector.toggle() }.keyboardShortcut("i", modifiers: [.command, .option])
        }
        CommandMenu("Go") {
            Button("Quick Search…") { quickSearchOrLink() }.keyboardShortcut("k", modifiers: .command)
            Divider()
            Button("Back") { model.goBack() }.keyboardShortcut("[", modifiers: .command).disabled(!model.canGoBack)
            Button("Forward") { model.goForward() }.keyboardShortcut("]", modifiers: .command).disabled(!model.canGoForward)
            Divider()
            Button("Ask AI…") { model.openAsk() }.keyboardShortcut("a", modifiers: [.command, .shift])
            Button("Sync Now") { model.syncNow() }.keyboardShortcut("r", modifiers: .command)
            Divider()
            Button("Trash") { model.select(.trash) }
        }
        CommandMenu("Format") {
            Button("Bold") { send(#selector(BlockNSTextView.toggleBold(_:))) }.keyboardShortcut("b", modifiers: .command)
            Button("Italic") { send(#selector(BlockNSTextView.toggleItalic(_:))) }.keyboardShortcut("i", modifiers: .command)
            Button("Code") { send(#selector(BlockNSTextView.toggleCode(_:))) }.keyboardShortcut("e", modifiers: .command)
            Button("Strikethrough") { send(#selector(BlockNSTextView.toggleStrike(_:))) }.keyboardShortcut("x", modifiers: [.command, .shift])
            Button("Link") { send(#selector(BlockNSTextView.toggleLink(_:))) }
        }
    }

    private func send(_ action: Selector) { NSApp.sendAction(action, to: nil, from: nil) }

    /// ⌘K links the selected text when the editor has a selection, otherwise opens search.
    private func quickSearchOrLink() {
        if let tv = NSApp.keyWindow?.firstResponder as? BlockNSTextView, !tv.isTitle, tv.selectedRange().length > 0 {
            tv.toggleLink(nil)
        } else {
            model.showQuickSwitcher = true
        }
    }
}
