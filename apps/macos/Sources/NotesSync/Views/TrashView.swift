import SwiftUI
import NotesSyncCore

struct TrashView: View {
    @Environment(AppModel.self) private var app
    @State private var confirmEmpty = false
    @State private var pendingDelete: LocalPage?

    var body: some View {
        let items = app.tree.trashRoots()
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("Trash", systemImage: "trash").font(.title2.weight(.semibold))
                Spacer()
                Button("Empty Trash", role: .destructive) { confirmEmpty = true }
                    .disabled(items.isEmpty)
            }
            .padding(.horizontal, 28).padding(.top, 30).padding(.bottom, 8)
            Text("Pages you delete stay here until you delete them forever. Restoring a page brings back its sub-pages too.")
                .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 28).padding(.bottom, 14)
            Divider()
            if items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "trash").font(.system(size: 34)).foregroundStyle(.tertiary)
                    Text("Trash is empty").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(items) { lp in
                        HStack(spacing: 10) {
                            Text(lp.page.icon ?? "📄").font(.system(size: 18))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(lp.page.displayTitle)
                                if let d = lp.page.deletedAt {
                                    Text("Deleted \(d.date.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Button("Restore") { app.restore(lp.id) }
                            Button("Delete forever", role: .destructive) { pendingDelete = lp }
                        }
                        .padding(.vertical, 3)
                    }
                }
                .listStyle(.inset)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .confirmationDialog("Delete everything in the Trash forever?", isPresented: $confirmEmpty, titleVisibility: .visible) {
            Button("Delete forever", role: .destructive) { app.emptyTrash() }
        } message: { Text("This can’t be undone, and it removes the pages from your server too.") }
        .confirmationDialog("Delete “\(pendingDelete?.page.displayTitle ?? "")” forever?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
            Button("Delete forever", role: .destructive) {
                if let p = pendingDelete { app.deleteForever(p.id) }
                pendingDelete = nil
            }
        } message: { Text("This can’t be undone, and it removes the page and its sub-pages from your server too.") }
    }
}
