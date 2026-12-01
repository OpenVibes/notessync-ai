import AppKit
import Observation
import SwiftUI
import NotesSyncCore

struct FocusTarget: Equatable {
    enum Caret: Equatable {
        case start, end
        case offset(Int)
        /// Keep the horizontal position (window coordinates) when moving between blocks.
        case x(CGFloat, top: Bool)
    }

    /// nil = the title field.
    var blockID: UUID?
    var caret: Caret
    var token = UUID()
    var created = Date()
}

struct SlashState: Equatable {
    var blockID: UUID
    var query: String
    var items: [SlashItem]
    var selected: Int
}

struct TextSelection: Equatable {
    var blockID: UUID
    var range: NSRange
    var text: String
}

struct PagePicker: Identifiable {
    let id = UUID()
    var onPick: @MainActor (LocalPage) -> Void
}

/// The state of the page that is open: its blocks, focus, slash menu and selection. All editing
/// logic lives in `NotesSyncCore.BlockOps`; this class wires it to the text views and to storage.
@MainActor
@Observable
final class EditorModel {
    private(set) var pageID: String?
    var blocks: [Block] = []
    var title = ""
    var readOnly = false
    var pendingFocus: FocusTarget?
    var slash: SlashState?
    var selection: TextSelection?
    /// Bumped when a layout-affecting change happened that SwiftUI cannot see (marker hiding).
    var layoutVersion = 0
    private(set) var focusedBlockID: UUID?
    private(set) var titleFocused = false

    @ObservationIgnored let undoManager = UndoManager()
    @ObservationIgnored var store: LocalStore?
    @ObservationIgnored var onEdited: (() -> Void)?
    @ObservationIgnored var onOpenPage: ((String) -> Void)?
    @ObservationIgnored var onAskAI: (() -> Void)?
    @ObservationIgnored var onAIAction: ((TransformAction) -> Void)?
    @ObservationIgnored var onPickPage: ((@escaping @MainActor (LocalPage) -> Void) -> Void)?
    @ObservationIgnored private var lastSaved = ""
    @ObservationIgnored private var views: [UUID: WeakTextView] = [:]
    @ObservationIgnored private var titleView: WeakTextView?
    @ObservationIgnored let slashPanel = SlashPanelController()

    struct WeakTextView { weak var view: BlockNSTextView? }

    // MARK: Loading

    func load(pageID id: String?) {
        slashCancel()
        undoManager.removeAllActions()
        selection = nil
        pendingFocus = nil
        typeAhead.removeAll()
        pageID = id
        guard let id, let lp = store?.page(id: id) else {
            blocks = []
            title = ""
            lastSaved = ""
            return
        }
        title = lp.page.title
        blocks = Markdown.parse(lp.page.content)
        BlockOps.ensureTrailingParagraph(&blocks)
        lastSaved = lp.page.content
    }

    /// The stored page changed under us (sync pulled a newer version, or another view edited it).
    func storeChanged(_ lp: LocalPage) {
        guard lp.id == pageID else { return }
        if lp.page.content != lastSaved {
            let focused = focusedBlockID.flatMap(index(of:))
            let offset = focused.flatMap { views[blocks[$0].id]?.view?.selectedRange().location }
            blocks = Markdown.parse(lp.page.content)
            BlockOps.ensureTrailingParagraph(&blocks)
            lastSaved = lp.page.content
            if let focused, let offset, focused < blocks.count {
                requestFocus(FocusTarget(blockID: blocks[focused].id, caret: .offset(min(offset, (blocks[focused].text as NSString).length))))
            }
            layoutVersion += 1
        }
        if lp.page.title != title, !titleFocused { title = lp.page.title }
    }

    // MARK: Saving

    private func save() {
        guard let pageID, !readOnly else { return }
        let md = Markdown.serialize(blocks)
        guard md != lastSaved else { return }
        lastSaved = md
        store?.setContent(id: pageID, md)
        onEdited?()
    }

    func titleChanged(_ newTitle: String) {
        guard let pageID, !readOnly else { return }
        let t = newTitle.replacingOccurrences(of: "\n", with: " ")
        title = t
        store?.setTitle(id: pageID, t)
        onEdited?()
    }

    // MARK: Lookups & views

    func index(of id: UUID) -> Int? { blocks.firstIndex { $0.id == id } }

    func register(_ view: BlockNSTextView) {
        if let id = view.blockID { views[id] = WeakTextView(view: view) } else { titleView = WeakTextView(view: view) }
    }

    func unregister(_ view: BlockNSTextView) {
        if let id = view.blockID {
            if views[id]?.view === view { views[id] = nil }
        } else if titleView?.view === view {
            titleView = nil
        }
    }

    func view(for id: UUID?) -> BlockNSTextView? { id.map { views[$0]?.view } ?? titleView?.view }

    func didFocus(_ id: UUID?) {
        if let id { focusedBlockID = id; titleFocused = false } else { titleFocused = true; focusedBlockID = nil }
    }

    func didBlur(_ id: UUID?) {
        if id == nil { titleFocused = false }
        if id != nil, focusedBlockID == id { focusedBlockID = nil }
        if slash?.blockID == id { slashCancel() }
    }

    // MARK: Text edits coming from the text views

    func userChangedText(_ id: UUID, text: String, selection sel: NSRange) {
        guard let i = index(of: id) else { return }
        blocks[i].text = text
        let snapshot = blocks
        if let caret = BlockOps.applyShortcut(&blocks, index: i, caret: sel.location) {
            registerUndo("Markdown shortcut", before: snapshot)
            focus(caret)
        }
        updateSlash(blockID: id, selection: sel)
        save()
    }

    func selectionChanged(blockID: UUID?, range: NSRange, text: String) {
        if let blockID, range.length > 0 {
            selection = TextSelection(blockID: blockID, range: range, text: text)
        } else if selection != nil {
            selection = nil
        }
        if let blockID, slash?.blockID == blockID, let view = views[blockID]?.view {
            updateSlash(blockID: blockID, selection: view.selectedRange())
        }
    }

    // MARK: Structural editing

    private func registerUndo(_ name: String, before: [Block]) {
        let after = blocks
        undoManager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated { target.applySnapshot(before, counterpart: after, name: name) }
        }
        undoManager.setActionName(name)
    }

    private func applySnapshot(_ target: [Block], counterpart: [Block], name: String) {
        let current = blocks
        blocks = target
        BlockOps.ensureTrailingParagraph(&blocks)
        slashCancel()
        undoManager.registerUndo(withTarget: self) { t in
            MainActor.assumeIsolated { t.applySnapshot(counterpart, counterpart: current, name: name) }
        }
        undoManager.setActionName(name)
        layoutVersion += 1
        save()
    }

    func focus(_ caret: EditorCaret) {
        guard blocks.indices.contains(caret.index) else { return }
        requestFocus(FocusTarget(blockID: blocks[caret.index].id, caret: .offset(caret.offset)))
    }

    func focusTitle() { requestFocus(FocusTarget(blockID: nil, caret: .end)) }

    func focusFirstBlock() {
        if let first = blocks.first { requestFocus(FocusTarget(blockID: first.id, caret: .start)) }
    }

    /// Click in the empty area below the last block.
    func focusEnd() {
        guard !readOnly else { return }
        if let last = blocks.last, last.kind == .paragraph, last.text.isEmpty {
            requestFocus(FocusTarget(blockID: last.id, caret: .end))
        } else if let last = blocks.last, last.kind == .paragraph {
            requestFocus(FocusTarget(blockID: last.id, caret: .end))
        } else {
            let before = blocks
            blocks.append(Block())
            registerUndo("New block", before: before)
            requestFocus(FocusTarget(blockID: blocks.last!.id, caret: .start))
            save()
        }
    }

    /// Return: true when handled here, false to let the text view insert a soft newline.
    func handleReturn(_ id: UUID, selection sel: NSRange) -> Bool {
        guard let i = index(of: id), !readOnly else { return false }
        let before = blocks
        switch BlockOps.returnKey(&blocks, index: i, selection: sel) {
        case .insertNewline:
            blocks = before
            return false
        case .changed(let caret):
            registerUndo("Return", before: before)
            focus(caret)
            slashCancel()
            save()
            return true
        }
    }

    func handleBackspaceAtStart(_ id: UUID) -> Bool {
        guard let i = index(of: id), !readOnly else { return false }
        let before = blocks
        guard let caret = BlockOps.backspaceAtStart(&blocks, index: i) else { return false }
        registerUndo("Delete", before: before)
        focus(caret)
        save()
        return true
    }

    func handleDeleteAtEnd(_ id: UUID) -> Bool {
        guard let i = index(of: id), !readOnly else { return false }
        let before = blocks
        guard let caret = BlockOps.deleteAtEnd(&blocks, index: i) else { return false }
        registerUndo("Delete", before: before)
        focus(caret)
        save()
        return true
    }

    func indent(_ id: UUID, outdent: Bool) -> Bool {
        guard let i = index(of: id), blocks[i].kind.isListItem, !readOnly else { return false }
        let before = blocks
        let changed = outdent ? BlockOps.outdent(&blocks, index: i) : BlockOps.indent(&blocks, index: i)
        if changed {
            registerUndo(outdent ? "Outdent" : "Indent", before: before)
            if let v = views[id]?.view { requestFocus(FocusTarget(blockID: id, caret: .offset(v.selectedRange().location))) }
            save()
        }
        return true  // Tab never types a tab character into a list item
    }

    func toggleTodo(_ id: UUID) {
        guard let i = index(of: id), !readOnly else { return }
        let before = blocks
        BlockOps.toggleTodo(&blocks, index: i)
        registerUndo("Toggle to-do", before: before)
        save()
    }

    func turnInto(_ id: UUID, _ kind: BlockKind) {
        guard let i = index(of: id), !readOnly else { return }
        let before = blocks
        let caret = BlockOps.convert(&blocks, index: i, to: kind)
        BlockOps.ensureTrailingParagraph(&blocks)
        registerUndo("Turn into", before: before)
        focus(caret)
        save()
    }

    func setCodeLanguage(_ id: UUID, _ language: String) {
        guard let i = index(of: id), case .code = blocks[i].kind else { return }
        blocks[i].kind = .code(language: language)
        save()
    }

    func deleteBlock(_ id: UUID) {
        guard let i = index(of: id), !readOnly else { return }
        let before = blocks
        blocks.remove(at: i)
        BlockOps.ensureTrailingParagraph(&blocks)
        registerUndo("Delete block", before: before)
        save()
    }

    // MARK: Moving the caret between blocks

    enum Direction { case up, down, left, right }

    /// Moves focus out of block `id` (nil = title). Returns false when there is nowhere to go.
    func moveFocus(from id: UUID?, _ direction: Direction, x: CGFloat?) -> Bool {
        func target(_ i: Int, top: Bool, atEnd: Bool) -> FocusTarget {
            let bid = blocks[i].id
            if direction == .up || direction == .down, let x { return FocusTarget(blockID: bid, caret: .x(x, top: top)) }
            return FocusTarget(blockID: bid, caret: atEnd ? .end : .start)
        }
        guard let id else {
            // Title: down/right go to the first block.
            if direction == .down || direction == .right, let first = BlockOps.nextTextBlock(blocks, after: -1) {
                requestFocus(target(first, top: true, atEnd: false))
                return true
            }
            return false
        }
        guard let i = index(of: id) else { return false }
        switch direction {
        case .up, .left:
            if let p = BlockOps.previousTextBlock(blocks, before: i) {
                requestFocus(target(p, top: false, atEnd: true))
                return true
            }
            requestFocus(FocusTarget(blockID: nil, caret: .end))
            return true
        case .down, .right:
            if let n = BlockOps.nextTextBlock(blocks, after: i) {
                requestFocus(target(n, top: true, atEnd: false))
                return true
            }
            return false
        }
    }

    // MARK: Applying focus requests

    enum TypeAhead {
        case text(Any)
        case command(Selector)
    }

    @ObservationIgnored var typeAhead: [TypeAhead] = []
    private static let focusPatience: TimeInterval = 1.0

    /// Sets a focus request. SwiftUI creates or updates the target view a moment later; until the
    /// request is applied, keystrokes are held back (see `shouldHold`) so fast typing after Return
    /// lands in the right block, in order.
    func requestFocus(_ target: FocusTarget) {
        pendingFocus = target
        scheduleWatchdog(target.token, after: 0.12)
    }

    /// Safety net: if no view update applied the request, apply it to whatever view exists.
    private func scheduleWatchdog(_ token: UUID, after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, let f = self.pendingFocus, f.token == token else { return }
            if let v = self.view(for: f.blockID), v.window != nil {
                self.apply(f, to: v)
            } else if Date().timeIntervalSince(f.created) < Self.focusPatience {
                self.scheduleWatchdog(token, after: 0.08)
            } else {
                self.abandonFocusRequest()
            }
        }
    }

    /// Should the text view hold this keystroke until the pending focus move has happened?
    func shouldHold() -> Bool {
        guard let f = pendingFocus else { return false }
        if Date().timeIntervalSince(f.created) > Self.focusPatience {
            abandonFocusRequest()
            return false
        }
        return true
    }

    func hold(_ event: TypeAhead) { typeAhead.append(event) }

    private func abandonFocusRequest() {
        pendingFocus = nil
        if let target = views.values.compactMap(\.view).first(where: { $0.window?.firstResponder === $0 }) ?? titleView?.view { replayTypeAhead(into: target) }
        typeAhead.removeAll()
    }

    private func replayTypeAhead(into view: BlockNSTextView) {
        let queued = typeAhead
        typeAhead = []
        for e in queued {
            switch e {
            case .text(let s): view.insertText(s, replacementRange: view.selectedRange())
            case .command(let sel): view.doCommand(by: sel)
            }
        }
    }

    /// Called from `updateNSView` and `viewDidMoveToWindow`: if a focus request targets this view,
    /// move the first responder there.
    func applyPendingFocus(to view: BlockNSTextView) {
        guard let f = pendingFocus, f.blockID == view.blockID else { return }
        DispatchQueue.main.async { [weak self, weak view] in
            guard let self, let view, self.pendingFocus?.token == f.token, view.window != nil else { return }
            self.apply(f, to: view)
        }
    }

    private func apply(_ f: FocusTarget, to view: BlockNSTextView) {
        guard pendingFocus?.token == f.token, let window = view.window else { return }
        pendingFocus = nil
        window.makeFirstResponder(view)
        let len = (view.string as NSString).length
        switch f.caret {
        case .start: view.setSelectedRange(NSRange(location: 0, length: 0))
        case .end: view.setSelectedRange(NSRange(location: len, length: 0))
        case .offset(let n): view.setSelectedRange(NSRange(location: max(0, min(n, len)), length: 0))
        case .x(let x, let top):
            let local = view.convert(NSPoint(x: x, y: 0), from: nil).x
            let y = top ? 1 : max(1, view.bounds.height - 1)
            let idx = view.characterIndexForInsertion(at: NSPoint(x: max(0, local), y: y))
            view.setSelectedRange(NSRange(location: max(0, min(idx, len)), length: 0))
        }
        view.scrollRangeToVisible(view.selectedRange())
        replayTypeAhead(into: view)
    }

    // MARK: Slash menu

    private func updateSlash(blockID: UUID, selection sel: NSRange) {
        guard let i = index(of: blockID), blocks[i].kind.hasInlineMarkdown || blocks[i].kind == .paragraph,
              !readOnly else { slashCancel(); return }
        let text = blocks[i].text
        guard text.hasPrefix("/"), !text.contains("\n"), sel.length == 0, sel.location >= 1 else { slashCancel(); return }
        let ns = text as NSString
        let query = ns.substring(with: NSRange(location: 1, length: min(sel.location, ns.length) - 1))
        let items = SlashMenu.items(matching: query)
        if items.isEmpty { slashCancel(); return }
        var selected = 0
        if let s = slash, s.blockID == blockID, s.query == query { selected = min(s.selected, items.count - 1) }
        slash = SlashState(blockID: blockID, query: query, items: items, selected: selected)
        presentSlashPanel()
    }

    func presentSlashPanel() {
        guard let s = slash, let view = views[s.blockID]?.view else { return }
        slashPanel.show(editor: self, near: view)
    }

    func slashMove(_ delta: Int) {
        guard var s = slash, !s.items.isEmpty else { return }
        s.selected = (s.selected + delta + s.items.count) % s.items.count
        slash = s
    }

    func slashCancel() {
        if slash != nil { slash = nil }
        slashPanel.hide()
    }

    func slashCommit(index chosen: Int? = nil) {
        guard let s = slash, let i = index(of: s.blockID) else { slashCancel(); return }
        let item = s.items[min(chosen ?? s.selected, s.items.count - 1)]
        slashCancel()
        // Remove "/query" from the block.
        let ns = blocks[i].text as NSString
        let remaining = ns.substring(from: min(ns.length, 1 + (s.query as NSString).length))
        let before = blocks
        blocks[i].text = remaining
        switch item.action {
        case .turnInto(let kind):
            let caret = BlockOps.convert(&blocks, index: i, to: kind)
            BlockOps.ensureTrailingParagraph(&blocks)
            registerUndo("Turn into \(item.title)", before: before)
            focus(caret)
        case .askAI:
            registerUndo("Slash", before: before)
            focus(EditorCaret(index: i, offset: 0))
            onAskAI?()
        case .ai(let action):
            registerUndo("Slash", before: before)
            focus(EditorCaret(index: i, offset: 0))
            onAIAction?(action)
        case .linkToPage:
            registerUndo("Slash", before: before)
            focus(EditorCaret(index: i, offset: 0))
            let id = blocks[i].id
            onPickPage? { [weak self] page in self?.insertPageLink(into: id, page: page) }
        }
        save()
    }

    // MARK: Inline helpers

    func openLink(_ url: String) {
        if let id = InlineMarkdown.pageID(fromURL: url) {
            onOpenPage?(id)
        } else if let u = URL(string: url) {
            NSWorkspace.shared.open(u)
        }
    }

    func insertPageLink(into blockID: UUID, page: LocalPage) {
        guard let i = index(of: blockID), blocks[i].kind.hasInlineMarkdown else { return }
        let before = blocks
        let link = InlineMarkdown.pageLink(title: page.page.title, id: page.id)
        let loc = views[blockID]?.view?.selectedRange().location ?? (blocks[i].text as NSString).length
        let ns = blocks[i].text as NSString
        blocks[i].text = ns.replacingCharacters(in: NSRange(location: min(loc, ns.length), length: 0), with: link + " ")
        registerUndo("Insert page link", before: before)
        focus(EditorCaret(index: i, offset: min(loc, ns.length) + (link as NSString).length + 1))
        save()
    }

    /// Multi-line paste: Markdown becomes blocks. Returns false when the text view should paste normally.
    func handlePaste(_ id: UUID, selection sel: NSRange, string: String) -> Bool {
        guard let i = index(of: id), !readOnly else { return false }
        let kind = blocks[i].kind
        guard kind.hasInlineMarkdown else { return false }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        // A URL pasted over a selection makes a link.
        if sel.length > 0, !trimmed.contains("\n"), !trimmed.contains(" "),
           trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            let edit = InlineFormat.toggle(.link, in: blocks[i].text, selection: sel, linkURL: trimmed)
            applyTextEdit(blockID: id, edit)
            return true
        }
        guard string.contains("\n") else { return false }
        let parsed = Markdown.parse(string)
        guard !parsed.isEmpty else { return false }
        let ns = blocks[i].text as NSString
        let pre = ns.substring(to: min(sel.location, ns.length))
        let post = ns.substring(from: min(NSMaxRange(sel), ns.length))
        let before = blocks
        var inserted = parsed
        var last = inserted.count - 1
        if pre.isEmpty && kind == .paragraph {
            // Replace the empty paragraph.
            blocks.remove(at: i)
            if !post.isEmpty {
                if inserted[last].kind.hasInlineMarkdown { inserted[last].text += post } else { inserted.append(Block(text: post)); last += 1 }
            }
            blocks.insert(contentsOf: inserted, at: i)
            registerUndo("Paste", before: before)
            focus(EditorCaret(index: i + last, offset: (inserted[last].text as NSString).length - (post as NSString).length))
        } else {
            blocks[i].text = pre
            if !post.isEmpty { inserted.append(Block(kind: .paragraph, text: post)) }
            blocks.insert(contentsOf: inserted, at: i + 1)
            registerUndo("Paste", before: before)
            focus(EditorCaret(index: i + parsed.count, offset: (parsed.last!.text as NSString).length))
        }
        BlockOps.ensureTrailingParagraph(&blocks)
        save()
        return true
    }

    /// Replace the text of a block with the result of `InlineFormat` and select the new range.
    func applyTextEdit(blockID: UUID, _ edit: TextEdit) {
        guard let i = index(of: blockID) else { return }
        blocks[i].text = edit.text
        requestFocus(FocusTarget(blockID: blockID, caret: .offset(edit.selection.location)))
        if edit.selection.length > 0, let v = views[blockID]?.view {
            DispatchQueue.main.async { [weak v] in v?.setSelectedRange(edit.selection) }
        }
        save()
    }

    // MARK: AI integration

    /// Plain Markdown of the whole page, or of the selection when there is one.
    var pageMarkdown: String { Markdown.serialize(blocks) }

    func insertMarkdown(_ markdown: String, replacingSelection: Bool, replacePage: Bool) {
        guard !readOnly else { return }
        let before = blocks
        if replacePage {
            blocks = Markdown.parse(markdown)
            if blocks.isEmpty { blocks = [Block(text: markdown)] }
            BlockOps.ensureTrailingParagraph(&blocks)
            registerUndo("AI replace", before: before)
            save()
            return
        }
        let anchor: Int
        if let sel = selection, let i = index(of: sel.blockID) {
            anchor = i
            if replacingSelection {
                let ns = blocks[i].text as NSString
                let pre = ns.substring(to: min(sel.range.location, ns.length))
                let post = ns.substring(from: min(NSMaxRange(sel.range), ns.length))
                let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.contains("\n") {
                    blocks[i].text = pre + trimmed + post
                } else {
                    blocks[i].text = pre
                    var new = Markdown.parse(markdown)
                    if !post.isEmpty { new.append(Block(text: post)) }
                    if pre.isEmpty && blocks[i].kind == .paragraph { blocks.remove(at: i); blocks.insert(contentsOf: new, at: i) }
                    else { blocks.insert(contentsOf: new, at: i + 1) }
                }
                BlockOps.ensureTrailingParagraph(&blocks)
                registerUndo("AI replace", before: before)
                self.selection = nil
                save()
                return
            }
        } else {
            // No selection: below the last non-empty block.
            anchor = max(0, (blocks.lastIndex { !$0.isEmptyParagraph } ?? -1))
            if blocks.isEmpty { blocks = [Block()] }
        }
        let caret = BlockOps.insertMarkdown(&blocks, after: blocks.isEmpty ? -1 : anchor, markdown: markdown)
        registerUndo("AI insert", before: before)
        focus(caret)
        save()
    }
}
