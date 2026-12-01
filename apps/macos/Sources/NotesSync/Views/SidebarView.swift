import SwiftUI
import UniformTypeIdentifiers
import NotesSyncCore

struct SidebarView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let outline = app.tree.outline(expanded: app.expanded)
        let favorites = app.tree.favorites()
        List(selection: Binding<Destination?>(get: { app.destination }, set: { if let d = $0 { app.select(d) } })) {
            Section {
                Button { app.showQuickSwitcher = true } label: {
                    Label { Text("Search") } icon: { Image(systemName: "magnifyingglass") }
                    Spacer()
                    Text("⌘K").font(.caption).foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }

            if !favorites.isEmpty {
                Section("Favorites") {
                    ForEach(favorites) { lp in
                        // Not tagged: the same page is selected in the tree below, and one row is enough.
                        PageRow(page: lp, depth: 0, hasChildren: false, showsDisclosure: false)
                            .background(RoundedRectangle(cornerRadius: 5).fill(app.currentPageID == lp.id ? Color.primary.opacity(0.10) : .clear))
                            .onTapGesture { app.open(lp.id) }
                    }
                }
            }

            Section("Pages") {
                ForEach(outline, id: \.page.id) { row in
                    PageRow(page: row.page, depth: row.depth, hasChildren: row.hasChildren, showsDisclosure: true)
                        .tag(Destination.page(row.page.id))
                }
                Button { app.newPage() } label: {
                    Label("New page", systemImage: "plus")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }

            Section {
                TrashRow().tag(Destination.trash)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                HStack(spacing: 6) {
                    SyncStatusButton()
                    Spacer(minLength: 0)
                    SettingsLink {
                        Image(systemName: "gearshape")
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.borderless)
                    .help("Settings (⌘,)")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .background(.bar)
        }
    }
}

// MARK: - Rows

private enum DropZone { case before, into, after }

private struct PageRow: View {
    @Environment(AppModel.self) private var app
    let page: LocalPage
    let depth: Int
    let hasChildren: Bool
    let showsDisclosure: Bool
    @State private var hovering = false
    @State private var zone: DropZone?
    @State private var renameText = ""
    @FocusState private var renameFocused: Bool

    private var isRenaming: Bool { app.renamingID == page.id }
    private let rowHeight: CGFloat = 26

    var body: some View {
        HStack(spacing: 4) {
            if showsDisclosure {
                Color.clear.frame(width: CGFloat(depth) * 14, height: 1)
                Button {
                    if app.expanded.contains(page.id) { app.expanded.remove(page.id) } else { app.expanded.insert(page.id) }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(app.expanded.contains(page.id) ? 90 : 0))
                        .foregroundStyle(.secondary)
                        .frame(width: 14, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(hasChildren ? 1 : 0)
                .disabled(!hasChildren)
            }
            Text(page.page.icon ?? "📄")
                .font(.system(size: 14))
                .frame(width: 20)
                .opacity(page.page.icon == nil ? 0.45 : 1)
                .popover(isPresented: Binding(get: { app.iconPickerFor == page.id }, set: { if !$0 { app.iconPickerFor = nil } }), arrowEdge: .trailing) {
                    EmojiPicker(current: page.page.icon) { app.setIcon(page.id, $0); app.iconPickerFor = nil }
                }
            if isRenaming {
                TextField("Untitled", text: $renameText)
                    .textFieldStyle(.plain)
                    .focused($renameFocused)
                    .onSubmit(commitRename)
                    .onExitCommand { app.renamingID = nil }
                    .onAppear { renameText = page.page.title; renameFocused = true }
                    .onChange(of: renameFocused) { _, f in if !f, app.renamingID == page.id { commitRename() } }
            } else {
                Text(page.page.displayTitle)
                    .lineLimit(1)
                    .foregroundStyle(page.page.title.isEmpty ? .secondary : .primary)
            }
            Spacer(minLength: 2)
            if page.page.isConflictCopy {
                Text("Conflict")
                    .font(.system(size: 9, weight: .semibold))
                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                    .background(Capsule().fill(Color.orange.opacity(0.22)))
                    .foregroundStyle(Color.orange)
                    .help("Both devices edited this page. This copy holds the changes that could not be merged.")
            }
            if let err = page.syncErrorDisplay {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red).font(.system(size: 11))
                    .help("The server rejected this page: \(err)")
            } else if page.dirty && !hovering {
                Circle().fill(Color.secondary.opacity(0.45)).frame(width: 5, height: 5).help("Waiting to sync")
            }
            if hovering && !isRenaming {
                Button { app.newPage(parent: page.id) } label: {
                    Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).frame(width: 18, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Add a sub-page")
            }
        }
        .frame(height: rowHeight)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .overlay(alignment: .top) { if zone == .before { dropLine } }
        .overlay(alignment: .bottom) { if zone == .after { dropLine } }
        .background(RoundedRectangle(cornerRadius: 5).fill(zone == .into ? Theme.accent.opacity(0.22) : .clear))
        .contextMenu { menu }
        .onDrag {
            app.draggingPageID = page.id
            return NSItemProvider(object: page.id as NSString)
        }
        .onDrop(of: [.plainText], delegate: PageDropDelegate(app: app, target: page, zone: $zone, rowHeight: rowHeight))
        .accessibilityLabel(page.page.displayTitle)
    }

    private var dropLine: some View {
        Rectangle().fill(Theme.accent).frame(height: 2).padding(.leading, CGFloat(depth) * 14 + 20)
    }

    private func commitRename() {
        guard app.renamingID == page.id else { return }
        app.renamingID = nil
        let t = renameText.trimmingCharacters(in: .whitespaces)
        if t != page.page.title { app.rename(page.id, to: t) }
    }

    @ViewBuilder
    private var menu: some View {
        Button("New sub-page") { app.newPage(parent: page.id) }
        Button("Rename") { app.renamingID = page.id }
        Button("Change icon…") { app.iconPickerFor = page.id }
        Button(page.page.isFavorite ? "Remove from Favorites" : "Add to Favorites") { app.toggleFavorite(page.id) }
        Button("Duplicate") { app.duplicate(page.id) }
        if page.page.isConflictCopy, let original = originalOfConflict {
            Divider()
            Button("Open original") { app.open(original.id) }
        }
        Divider()
        Button("Move to Trash", role: .destructive) { app.moveToTrash(page.id) }
    }

    private var originalOfConflict: LocalPage? {
        let base = String(page.page.title.dropLast(Page.conflictSuffix.count)).trimmingCharacters(in: .whitespaces)
        return app.tree.pages.values.first { $0.page.title == base && $0.page.parentId == page.page.parentId && $0.id != page.id }
    }
}

private struct PageDropDelegate: DropDelegate {
    let app: AppModel
    let target: LocalPage
    @Binding var zone: DropZone?
    let rowHeight: CGFloat

    private func zone(at y: CGFloat) -> DropZone {
        if y < rowHeight * 0.28 { return .before }
        if y > rowHeight * 0.72 { return .after }
        return .into
    }

    func validateDrop(info: DropInfo) -> Bool {
        guard let dragged = app.draggingPageID, dragged != target.id else { return false }
        // A page cannot move below its own descendants.
        return !app.tree.ancestors(of: target.id).contains { $0.id == dragged }
    }

    func dropEntered(info: DropInfo) { zone = zone(at: info.location.y) }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        zone = zone(at: info.location.y)
        return DropProposal(operation: .move)
    }
    func dropExited(info: DropInfo) { zone = nil }

    func performDrop(info: DropInfo) -> Bool {
        defer { zone = nil; app.draggingPageID = nil }
        guard let dragged = app.draggingPageID, dragged != target.id else { return false }
        switch zone(at: info.location.y) {
        case .into:
            app.movePage(dragged, toParent: target.id, before: nil)
        case .before:
            app.movePage(dragged, toParent: target.page.parentId, before: target.id)
        case .after:
            let siblings = target.page.parentId.map { app.tree.children(of: $0) } ?? app.tree.roots()
            let idx = siblings.firstIndex { $0.id == target.id }
            var next = idx.flatMap { siblings[safe: $0 + 1] }
            if next?.id == dragged { next = idx.flatMap { siblings[safe: $0 + 2] } }
            app.movePage(dragged, toParent: target.page.parentId, before: next?.id)
        }
        return true
    }
}

private struct TrashRow: View {
    @Environment(AppModel.self) private var app
    @State private var targeted = false

    var body: some View {
        let count = app.tree.trashRoots().count
        HStack {
            Label("Trash", systemImage: "trash")
            Spacer()
            if count > 0 { Text("\(count)").font(.caption).foregroundStyle(.secondary) }
        }
        .padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 5).fill(targeted ? Theme.accent.opacity(0.22) : .clear))
        .onDrop(of: [.plainText], isTargeted: $targeted) { _ in
            guard let id = app.draggingPageID else { return false }
            app.draggingPageID = nil
            app.moveToTrash(id)
            return true
        }
    }
}

// MARK: - Sync status

struct SyncStatusButton: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Button { app.syncNow() } label: {
            TimelineView(.periodic(from: .now, by: 20)) { _ in
                HStack(spacing: 7) {
                    icon
                    VStack(alignment: .leading, spacing: 0) {
                        Text(title).font(.system(size: 12, weight: .medium))
                        Text(subtitle).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .help("Sync now (⌘R)")
        .accessibilityLabel("Sync status: \(title). \(subtitle)")
    }

    private var status: SyncStatus { app.syncStatus }

    @ViewBuilder
    private var icon: some View {
        switch status.state {
        case .syncing: ProgressView().controlSize(.mini).frame(width: 16, height: 16)
        case .synced: Image(systemName: "checkmark.icloud").foregroundStyle(.green).frame(width: 16)
        case .offline: Image(systemName: "icloud.slash").foregroundStyle(.orange).frame(width: 16)
        case .error: Image(systemName: "exclamationmark.icloud").foregroundStyle(.red).frame(width: 16)
        case .needsLogin: Image(systemName: "person.crop.circle.badge.exclamationmark").foregroundStyle(.red).frame(width: 16)
        }
    }

    private var title: String {
        switch status.state {
        case .synced: return status.pending > 0 ? "Saved" : "Synced"
        case .syncing: return "Syncing…"
        case .offline: return "Offline"
        case .error: return "Sync error"
        case .needsLogin: return "Log in again"
        }
    }

    private var subtitle: String {
        var parts: [String] = []
        switch status.state {
        case .error(let m): parts.append(m)
        case .synced:
            if let d = status.lastSync { parts.append(SyncStatusButton.relative(d)) }
        case .offline, .needsLogin, .syncing:
            if let d = status.lastSync { parts.append("last " + SyncStatusButton.relative(d)) }
        }
        if status.pending > 0 { parts.append("\(status.pending) pending") }
        if status.conflicts > 0 { parts.append("\(status.conflicts) conflict\(status.conflicts == 1 ? "" : "s")") }
        return parts.isEmpty ? "Click to sync" : parts.joined(separator: " · ")
    }

    static func relative(_ date: Date) -> String {
        let s = Int(Date().timeIntervalSince(date))
        if s < 10 { return "just now" }
        if s < 60 { return "\(s)s ago" }
        if s < 3600 { return "\(s / 60) min ago" }
        if s < 86400 { return "\(s / 3600) h ago" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}
