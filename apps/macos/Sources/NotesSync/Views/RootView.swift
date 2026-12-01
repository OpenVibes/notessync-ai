import SwiftUI
import NotesSyncCore

struct RootView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 230, ideal: 272, max: 400)
        } detail: {
            detail
                .inspector(isPresented: $app.showInspector) {
                    AIInspectorView()
                        .inspectorColumnWidth(min: 290, ideal: 350, max: 500)
                }
        }
        .navigationTitle(app.currentPage?.page.displayTitle ?? (app.destination == .trash ? "Trash" : "NotesSync AI"))
        .toolbar { toolbar }
        .background(WindowConfigurator())
        .overlay {
            if app.showQuickSwitcher || app.pagePicker != nil {
                QuickSwitcherView(picker: app.pagePicker) {
                    app.showQuickSwitcher = false
                    app.pagePicker = nil
                }
                .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            if let t = app.toast {
                Text(t)
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1)))
                    .shadow(radius: 8, y: 2)
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.15), value: app.toast)
        .sheet(isPresented: Binding(get: { !app.isLoggedIn }, set: { _ in })) {
            LoginView().interactiveDismissDisabled()
        }
        .sheet(item: $app.transformJob) { job in
            AITransformSheet(job: job)
        }
        .frame(minWidth: 880, minHeight: 560)
        .tint(Theme.accent)
        .task { app.bootstrap() }
    }

    @ViewBuilder
    private var detail: some View {
        switch app.destination {
        case .page(let id):
            if let lp = app.tree.page(id) {
                PageView(page: lp).id(id)
            } else {
                EmptyDetail()
            }
        case .trash:
            TrashView()
        case nil:
            EmptyDetail()
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { app.goBack() } label: { Image(systemName: "chevron.left") }
                .disabled(!app.canGoBack)
                .help("Back (⌘[)")
            Button { app.goForward() } label: { Image(systemName: "chevron.right") }
                .disabled(!app.canGoForward)
                .help("Forward (⌘])")
        }
        ToolbarItem(placement: .principal) {
            Breadcrumb()
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if let page = app.currentPage, app.destination != .trash {
                Button { app.toggleFavorite(page.id) } label: {
                    Image(systemName: page.page.isFavorite ? "star.fill" : "star")
                        .foregroundStyle(page.page.isFavorite ? Color.yellow : Color.primary)
                }
                .help(page.page.isFavorite ? "Remove from Favorites" : "Add to Favorites")
                AIActionsMenu()
            }
            Button { app.showInspector.toggle() } label: { Image(systemName: "sidebar.right") }
                .help("Ask AI panel (⌥⌘I)")
            SyncToolbarIndicator()
        }
    }
}

private struct EmptyDetail: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "note.text").font(.system(size: 44, weight: .light)).foregroundStyle(.tertiary)
            Text(app.tree.roots().isEmpty ? "No pages yet" : "Select a page")
                .font(.title3.weight(.semibold))
            Text(app.tree.roots().isEmpty ? "Create your first page to start writing." : "Pick a page from the sidebar, or press ⌘K to search.")
                .foregroundStyle(.secondary)
            Button { app.newPage() } label: { Label("New page", systemImage: "plus") }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }
}

private struct Breadcrumb: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 4) {
            if app.destination == .trash {
                Label("Trash", systemImage: "trash").font(.system(size: 13, weight: .medium))
            } else if let page = app.currentPage {
                ForEach(app.tree.ancestors(of: page.id)) { a in
                    Button { app.open(a.id) } label: {
                        Text("\(a.page.icon ?? "") \(a.page.displayTitle)".trimmingCharacters(in: .whitespaces))
                            .lineLimit(1)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    Text("/").foregroundStyle(.quaternary)
                }
                Text("\(page.page.icon ?? "") \(page.page.displayTitle)".trimmingCharacters(in: .whitespaces))
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                if page.page.isConflictCopy {
                    Text("Conflict")
                        .font(.system(size: 9, weight: .semibold))
                        .padding(.horizontal, 5).padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.orange.opacity(0.22)))
                        .foregroundStyle(Color.orange)
                }
            } else {
                Text("NotesSync AI").font(.system(size: 13, weight: .medium))
            }
        }
        .font(.system(size: 13))
        .frame(maxWidth: 520)
    }
}

private struct AIActionsMenu: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let hasSelection = app.editor.selection != nil
        Menu {
            Section(hasSelection ? "On the selected text" : "On this page") {
                ForEach(TransformAction.allCases) { action in
                    Button { app.startTransform(action) } label: { Label(action.title, systemImage: action.symbol) }
                }
            }
            Divider()
            Button { app.openAsk() } label: { Label("Ask AI about your notes…", systemImage: "bubble.left.and.text.bubble.right") }
        } label: {
            Label("AI", systemImage: "sparkles")
        }
        .menuIndicator(.hidden)
        .help(hasSelection ? "AI actions on the selection" : "AI actions on this page")
    }
}

private struct SyncToolbarIndicator: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Button { app.syncNow() } label: {
            switch app.syncStatus.state {
            case .syncing:
                ProgressView().controlSize(.small)
            case .synced:
                Image(systemName: app.syncStatus.pending > 0 ? "icloud.and.arrow.up" : "checkmark.icloud")
            case .offline:
                Image(systemName: "icloud.slash").foregroundStyle(.orange)
            case .error:
                Image(systemName: "exclamationmark.icloud").foregroundStyle(.red)
            case .needsLogin:
                Image(systemName: "person.crop.circle.badge.exclamationmark").foregroundStyle(.red)
            }
        }
        .help(help)
    }

    private var help: String {
        let s = app.syncStatus
        switch s.state {
        case .synced: return "Synced" + (s.pending > 0 ? " · \(s.pending) pending" : "") + ". Click to sync now."
        case .syncing: return "Syncing…"
        case .offline: return "Offline" + (s.pending > 0 ? " · \(s.pending) changes waiting" : "") + ". Click to retry."
        case .error(let m): return "Sync error: \(m)"
        case .needsLogin: return "Log in again to sync."
        }
    }
}

/// Hides the window title text (the toolbar shows a breadcrumb instead) while keeping the title for
/// Mission Control and the Window menu.
private struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { v.window?.titleVisibility = .hidden }
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { nsView.window?.titleVisibility = .hidden }
    }
}
