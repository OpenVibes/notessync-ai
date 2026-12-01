import AppKit
import SwiftUI
import NotesSyncCore

/// SwiftUI wrapper for one `BlockNSTextView`. `blockID == nil` makes it the page title.
struct BlockTextView: NSViewRepresentable {
    let editor: EditorModel
    let blockID: UUID?
    let kind: BlockKind
    let text: String
    var placeholder: String = ""
    var alwaysShowPlaceholder = false
    var editable = true
    /// Reading these in `body` makes SwiftUI call `updateNSView` when a focus request or layout change arrives.
    var focusToken: UUID?
    var layoutVersion = 0

    func makeNSView(context: Context) -> BlockNSTextView {
        let tv = BlockNSTextView.make()
        tv.blockID = blockID
        tv.editor = editor
        tv.isTitle = blockID == nil
        tv.delegate = context.coordinator
        tv.blockKind = kind
        tv.string = text
        tv.placeholder = placeholder
        tv.alwaysShowPlaceholder = alwaysShowPlaceholder
        tv.isEditable = editable
        tv.restyle()
        editor.register(tv)
        return tv
    }

    func updateNSView(_ tv: BlockNSTextView, context: Context) {
        context.coordinator.parent = self
        tv.editor = editor
        tv.blockID = blockID
        tv.isEditable = editable
        tv.placeholder = placeholder
        tv.alwaysShowPlaceholder = alwaysShowPlaceholder
        var needsStyle = false
        if tv.blockKind != kind {
            tv.blockKind = kind
            needsStyle = true
        }
        if tv.string != text {
            let sel = tv.selectedRange()
            tv.string = text
            let len = (text as NSString).length
            tv.setSelectedRange(NSRange(location: min(sel.location, len), length: 0))
            needsStyle = true
        }
        if needsStyle { tv.restyle() }
        editor.register(tv)
        editor.applyPendingFocus(to: tv)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView tv: BlockNSTextView, context: Context) -> CGSize? {
        // SwiftUI also asks with 0 / unspecified widths (minimum and ideal size). Measuring at those
        // would collapse the text container to one letter per line, so answer without touching it.
        guard let width = proposal.width, width >= 100, width.isFinite else {
            return CGSize(width: proposal.width.map { max($0, 0) } ?? 600, height: tv.lastHeight)
        }
        let h = tv.height(forWidth: width)
        tv.lastHeight = h
        return CGSize(width: width, height: h)
    }

    static func dismantleNSView(_ tv: BlockNSTextView, coordinator: Coordinator) {
        tv.editor?.unregister(tv)
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    // MARK: Delegate

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: BlockTextView
        init(parent: BlockTextView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? BlockNSTextView else { return }
            let editor = parent.editor
            if tv.isTitle {
                editor.titleChanged(tv.string)
            } else if let id = tv.blockID {
                editor.userChangedText(id, text: tv.string, selection: tv.selectedRange())
            }
            tv.restyle()
            tv.invalidateIntrinsicContentSize()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = notification.object as? BlockNSTextView else { return }
            if tv.hidesMarkersWhenAway { tv.restyle() }
            tv.window?.invalidateCursorRects(for: tv)
            guard !tv.isTitle else { return }
            let range = tv.selectedRange()
            let text = range.length > 0 ? (tv.string as NSString).substring(with: range) : ""
            parent.editor.selectionChanged(blockID: tv.blockID, range: range, text: text)
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard let tv = textView as? BlockNSTextView else { return false }
            let editor = parent.editor
            let range = tv.selectedRange()
            let length = (tv.string as NSString).length

            // The slash menu owns the arrow keys, Return, Tab and Escape while it is open.
            if let s = editor.slash, s.blockID == tv.blockID {
                switch selector {
                case #selector(NSResponder.moveUp(_:)): editor.slashMove(-1); return true
                case #selector(NSResponder.moveDown(_:)): editor.slashMove(1); return true
                case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
                    editor.slashCommit(); return true
                case #selector(NSResponder.cancelOperation(_:)): editor.slashCancel(); return true
                default: break
                }
            }

            if tv.isTitle {
                switch selector {
                case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
                    editor.focusFirstBlock(); return true
                case #selector(NSResponder.moveDown(_:)):
                    if tv.caretIsOnEdgeLine(first: false) { return editor.moveFocus(from: nil, .down, x: tv.caretWindowX) }
                case #selector(NSResponder.moveRight(_:)):
                    if range.length == 0, range.location >= length { return editor.moveFocus(from: nil, .right, x: nil) }
                default: break
                }
                return false
            }
            guard let id = tv.blockID else { return false }

            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                return editor.handleReturn(id, selection: range)
            case #selector(NSResponder.deleteBackward(_:)):
                if range.location == 0, range.length == 0 { return editor.handleBackspaceAtStart(id) }
            case #selector(NSResponder.deleteForward(_:)):
                if range.length == 0, range.location >= length { return editor.handleDeleteAtEnd(id) }
            case #selector(NSResponder.insertTab(_:)):
                if tv.blockKind.isListItem { return editor.indent(id, outdent: false) }
                if case .code = tv.blockKind { return false }
                if case .table = tv.blockKind { return false }
                return true
            case #selector(NSResponder.insertBacktab(_:)):
                if tv.blockKind.isListItem { return editor.indent(id, outdent: true) }
                return true
            case #selector(NSResponder.moveUp(_:)):
                if tv.caretIsOnEdgeLine(first: true) { return editor.moveFocus(from: id, .up, x: tv.caretWindowX) }
            case #selector(NSResponder.moveDown(_:)):
                if tv.caretIsOnEdgeLine(first: false) { return editor.moveFocus(from: id, .down, x: tv.caretWindowX) }
            case #selector(NSResponder.moveLeft(_:)):
                if range.location == 0, range.length == 0 { return editor.moveFocus(from: id, .left, x: nil) }
            case #selector(NSResponder.moveRight(_:)):
                if range.length == 0, range.location >= length { return editor.moveFocus(from: id, .right, x: nil) }
            default: break
            }
            return false
        }
    }
}
