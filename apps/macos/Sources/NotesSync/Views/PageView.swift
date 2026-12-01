import SwiftUI
import NotesSyncCore

/// The open page: banners, icon + title, the block editor, sub-pages.
struct PageView: View {
    @Environment(AppModel.self) private var app
    let page: LocalPage

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    banners
                    PageHeader(page: page)
                        .padding(.top, 52)
                        .padding(.bottom, 14)
                    BlockEditorView(editor: app.editor)
                    SubPagesSection(page: page)
                        .padding(.top, 28)
                    Color.clear
                        .frame(height: 240)
                        .contentShape(Rectangle())
                        .onTapGesture { app.editor.focusEnd() }
                }
                .frame(maxWidth: Theme.editorMaxWidth, alignment: .leading)
                .padding(.horizontal, 48)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    @ViewBuilder
    private var banners: some View {
        VStack(spacing: 8) {
            if app.editor.readOnly {
                banner(icon: "trash", tint: .red, text: "This page is in the Trash.", actions: {
                    Button("Restore") { app.restore(page.id) }
                    Button("Delete forever", role: .destructive) { app.deleteForever(page.id) }
                })
            }
            if page.page.isConflictCopy {
                banner(icon: "arrow.triangle.merge", tint: .orange,
                       text: "Conflict copy: this holds changes from another device that could not be merged automatically. Compare it with the original, then delete one.", actions: {
                    if let original = original { Button("Open original") { app.open(original.id) } }
                    Button("Not a conflict anymore") { app.rename(page.id, to: String(page.page.title.dropLast(Page.conflictSuffix.count)).trimmingCharacters(in: .whitespaces)) }
                })
            }
            if let err = page.syncErrorDisplay {
                banner(icon: "exclamationmark.triangle.fill", tint: .red, text: "The server rejected this page: \(err)", actions: {
                    Button("Try again") { app.editor.titleChanged(app.editor.title); app.syncNow() }
                })
            }
        }
        .padding(.top, 14)
    }

    private var original: LocalPage? {
        let base = String(page.page.title.dropLast(Page.conflictSuffix.count)).trimmingCharacters(in: .whitespaces)
        return app.tree.pages.values.first { $0.page.title == base && $0.page.parentId == page.page.parentId && $0.id != page.id }
    }

    private func banner<A: View>(icon: String, tint: Color, text: String, @ViewBuilder actions: () -> A) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(tint).padding(.top, 1)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            HStack { actions() }.controlSize(.small)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 8).fill(tint.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(tint.opacity(0.25)))
    }
}

private struct PageHeader: View {
    @Environment(AppModel.self) private var app
    let page: LocalPage
    @State private var hovering = false
    @State private var showPicker = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Button { showPicker = true } label: {
                    if let icon = page.page.icon {
                        Text(icon).font(.system(size: 64)).frame(height: 76)
                    } else {
                        Label("Add icon", systemImage: "face.smiling")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                            .opacity(hovering ? 1 : 0)
                            .frame(height: 30)
                    }
                }
                .buttonStyle(.plain)
                .disabled(app.editor.readOnly)
                .help("Change icon")
                .popover(isPresented: $showPicker, arrowEdge: .bottom) {
                    EmojiPicker(current: page.page.icon) { app.setIcon(page.id, $0); showPicker = false }
                }
                .accessibilityLabel("Page icon")
                Spacer()
            }
            BlockTextView(editor: app.editor, blockID: nil, kind: .heading(1), text: app.editor.title,
                          placeholder: "Untitled", alwaysShowPlaceholder: true, editable: !app.editor.readOnly,
                          focusToken: app.editor.pendingFocus?.blockID == nil ? app.editor.pendingFocus?.token : nil,
                          layoutVersion: app.editor.layoutVersion)
                .accessibilityLabel("Page title")
        }
        .onHover { hovering = $0 }
    }
}

private struct SubPagesSection: View {
    @Environment(AppModel.self) private var app
    let page: LocalPage

    var body: some View {
        let kids = app.tree.children(of: page.id)
        VStack(alignment: .leading, spacing: 4) {
            if !kids.isEmpty {
                Text("Sub-pages").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).padding(.bottom, 2)
                ForEach(kids) { kid in
                    Button { app.open(kid.id) } label: {
                        HStack(spacing: 8) {
                            Text(kid.page.icon ?? "📄").font(.system(size: 16))
                            Text(kid.page.displayTitle).underline(false)
                            if kid.page.isConflictCopy {
                                Text("Conflict").font(.system(size: 9, weight: .semibold)).padding(.horizontal, 5).padding(.vertical, 1.5)
                                    .background(Capsule().fill(Color.orange.opacity(0.22))).foregroundStyle(Color.orange)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SubPageButtonStyle())
                }
            }
            if !app.editor.readOnly {
                Button { app.newPage(parent: page.id) } label: {
                    Label("Add sub-page", systemImage: "plus")
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .contentShape(Rectangle())
                }
                .buttonStyle(SubPageButtonStyle())
            }
        }
    }
}

private struct SubPageButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: 6).fill(configuration.isPressed ? Color.primary.opacity(0.10) : Color.primary.opacity(0.0001)))
    }
}
