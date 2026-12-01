import AppKit
import SwiftUI
import NotesSyncCore

/// A floating, non-activating panel under the caret: it never takes keyboard focus, so typing keeps
/// going into the text view while the list filters.
@MainActor
final class SlashPanelController {
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private var panel: Panel?
    private var host: NSHostingView<SlashMenuView>?
    private weak var parent: NSWindow?

    static let rowHeight: CGFloat = 40
    static let width: CGFloat = 300

    func show(editor: EditorModel, near view: BlockNSTextView) {
        guard let window = view.window, let state = editor.slash else { return }
        if panel == nil {
            let p = Panel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 200),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.becomesKeyOnlyIfNeeded = true
            p.hidesOnDeactivate = false
            let h = NSHostingView(rootView: SlashMenuView(editor: editor))
            h.sizingOptions = []
            p.contentView = h
            panel = p
            host = h
        }
        guard let panel else { return }
        let rows = min(state.items.count, 8)
        let height = CGFloat(rows) * Self.rowHeight + 12
        let caret = view.caretScreenRect()
        var origin = NSPoint(x: caret.minX - 8, y: caret.minY - height - 6)
        if let screen = window.screen ?? NSScreen.main {
            if origin.y < screen.visibleFrame.minY { origin.y = caret.maxY + 6 }
            origin.x = min(origin.x, screen.visibleFrame.maxX - Self.width - 8)
        }
        panel.setFrame(NSRect(origin: origin, size: NSSize(width: Self.width, height: height)), display: true)
        host?.frame = NSRect(origin: .zero, size: NSSize(width: Self.width, height: height))
        if parent !== window {
            parent?.removeChildWindow(panel)
            window.addChildWindow(panel, ordered: .above)
            parent = window
        }
        panel.orderFront(nil)
    }

    func hide() {
        guard let panel else { return }
        parent?.removeChildWindow(panel)
        parent = nil
        panel.orderOut(nil)
    }
}

struct SlashMenuView: View {
    let editor: EditorModel

    var body: some View {
        let state = editor.slash
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array((state?.items ?? []).enumerated()), id: \.element.id) { idx, item in
                        row(item, selected: idx == state?.selected)
                            .id(item.id)
                            .contentShape(Rectangle())
                            .onTapGesture { editor.slashCommit(index: idx) }
                    }
                }
                .padding(6)
            }
            .onChange(of: state?.selected) { _, new in
                if let new, let item = state?.items[safe: new] { proxy.scrollTo(item.id) }
            }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.10)))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func row(_ item: SlashItem, selected: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.symbol)
                .font(.system(size: 14))
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                .foregroundStyle(item.section == "AI" ? Theme.accent : Color.primary)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.system(size: 13, weight: .medium))
                Text(item.subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .frame(height: SlashPanelController.rowHeight - 2)
        .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Theme.accent.opacity(0.16) : .clear))
        .padding(.vertical, 1)
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
