import AppKit
import NotesSyncCore

/// One block of the page (or the title): a TextKit 1 text view that grows with its text. The block's
/// source text is Markdown; this view only *styles* it, so what is stored is exactly what was typed.
final class BlockNSTextView: NSTextView {
    /// nil for the title field.
    var blockID: UUID?
    weak var editor: EditorModel?
    var blockKind: BlockKind = .paragraph
    var isTitle = false
    var placeholder = ""
    var alwaysShowPlaceholder = false
    var styleToken = ""
    /// Last height SwiftUI measured at a real width.
    var lastHeight: CGFloat = 24

    override var undoManager: UndoManager? { editor?.undoManager ?? super.undoManager }

    static func make() -> BlockNSTextView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        let tv = BlockNSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 24), textContainer: container)
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.isVerticallyResizable = false
        tv.isHorizontallyResizable = false
        tv.textContainerInset = .zero
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = true
        tv.isGrammarCheckingEnabled = false
        tv.usesFontPanel = false
        tv.usesRuler = false
        tv.insertionPointColor = Theme.accentNS
        tv.selectedTextAttributes = [.backgroundColor: Theme.accentNS.withAlphaComponent(0.28)]
        tv.setAccessibilityRole(.textArea)
        return tv
    }

    // MARK: Size

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncContainerWidth()
    }

    override func layout() {
        super.layout()
        syncContainerWidth()
    }

    /// The text container always follows the view's real width (a measurement at another width may
    /// have changed it in between).
    private func syncContainerWidth() {
        guard let tc = textContainer, bounds.width > 40 else { return }
        let w = bounds.width - textContainerInset.width * 2
        if abs(tc.containerSize.width - w) > 0.5 { tc.containerSize = NSSize(width: w, height: .greatestFiniteMagnitude) }
    }

    /// Height needed to show all the text at `width`.
    func height(forWidth width: CGFloat) -> CGFloat {
        guard let lm = layoutManager, let tc = textContainer else { return 24 }
        let w = max(40, width)
        if abs(tc.containerSize.width - w) > 0.5 {
            tc.containerSize = NSSize(width: w, height: .greatestFiniteMagnitude)
            if abs(bounds.width - w) > 0.5 { needsLayout = true }
        }
        lm.ensureLayout(for: tc)
        let used = lm.usedRect(for: tc).height
        let font = (typingAttributes[.font] as? NSFont) ?? .systemFont(ofSize: 16)
        let spacing = (typingAttributes[.paragraphStyle] as? NSParagraphStyle)?.lineSpacing ?? 0
        let oneLine = lm.defaultLineHeight(for: font) + spacing
        return ceil(max(used, oneLine))
    }

    // MARK: Styling

    var hidesMarkersWhenAway: Bool { blockKind.hasInlineMarkdown && !isTitle }

    /// Re-applies fonts, colours and inline-Markdown looks to the whole text. Attribute-only: never
    /// touches the characters or the selection.
    func restyle() {
        guard let storage = textStorage, !hasMarkedText() else { return }
        let full = NSRange(location: 0, length: storage.length)
        let base = isTitle ? BlockStyle.title() : BlockStyle.attributes(for: blockKind)
        storage.beginEditing()
        storage.setAttributes(base, range: full)
        if blockKind.hasInlineMarkdown, !isTitle, full.length > 0 {
            let sel = selectedRange()
            let focused = window?.firstResponder === self
            for span in InlineMarkdown.spans(in: storage.string) {
                let touched = focused && sel.location <= NSMaxRange(span.range) && NSMaxRange(sel) >= span.range.location
                BlockStyle.apply(span, to: storage, hideMarkers: !touched)
            }
        }
        storage.endEditing()
        typingAttributes = base
        needsDisplay = true
    }

    // MARK: Placeholder

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty, alwaysShowPlaceholder || window?.firstResponder === self else { return }
        var attrs = isTitle ? BlockStyle.title() : BlockStyle.attributes(for: blockKind)
        attrs[.foregroundColor] = NSColor.tertiaryLabelColor
        attrs[.strikethroughStyle] = nil
        let origin = textContainerOrigin
        NSAttributedString(string: placeholder, attributes: attrs).draw(at: NSPoint(x: origin.x, y: origin.y))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { editor?.applyPendingFocus(to: self) }
    }

    // While a focus move is pending, typing is held back and replayed into the new block, in order.
    override func insertText(_ string: Any, replacementRange: NSRange) {
        if let editor, editor.shouldHold() { editor.hold(.text(string)); return }
        super.insertText(string, replacementRange: replacementRange)
    }

    override func doCommand(by selector: Selector) {
        if let editor, editor.shouldHold() { editor.hold(.command(selector)); return }
        super.doCommand(by: selector)
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            editor?.didFocus(blockID)
            restyle()
        }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok {
            editor?.didBlur(blockID)
            DispatchQueue.main.async { [weak self] in self?.restyle(); self?.needsDisplay = true }
        }
        return ok
    }

    // MARK: Caret geometry

    /// Horizontal position of the caret in window coordinates.
    var caretWindowX: CGFloat {
        guard let lm = layoutManager, let tc = textContainer else { return 0 }
        let loc = selectedRange().location
        let len = (string as NSString).length
        let x: CGFloat
        if len == 0 {
            x = 0
        } else {
            let glyph = lm.glyphIndexForCharacter(at: min(loc, len - 1))
            let rect = lm.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: tc)
            x = loc >= len ? rect.maxX : rect.minX
        }
        return convert(NSPoint(x: x + textContainerOrigin.x, y: 0), to: nil).x
    }

    /// Is the caret on the first (or last) visual line of the block?
    func caretIsOnEdgeLine(first: Bool) -> Bool {
        guard let lm = layoutManager, textContainer != nil else { return true }
        let len = (string as NSString).length
        if len == 0 { return true }
        let loc = selectedRange().location
        if first {
            if loc == 0 { return true }
            let glyph = lm.glyphIndexForCharacter(at: min(loc, len - 1))
            var r = NSRange()
            let line = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &r)
            return r.location == 0 || line.minY <= lm.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).minY + 0.5
        } else {
            if loc >= len { return true }
            let glyph = lm.glyphIndexForCharacter(at: loc)
            var r = NSRange()
            _ = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &r)
            return NSMaxRange(r) >= lm.numberOfGlyphs
        }
    }

    /// Screen rectangle of the caret (for positioning the slash menu).
    func caretScreenRect() -> NSRect {
        var actual = NSRange()
        let r = firstRect(forCharacterRange: NSRange(location: selectedRange().location, length: 0), actualRange: &actual)
        return r
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        // Shift/Option-Return: soft line break inside the block.
        if (event.keyCode == 36 || event.keyCode == 76), event.modifierFlags.intersection([.shift, .option]) != [] {
            if !isTitle { insertNewlineIgnoringFieldEditor(self) }
            return
        }
        super.keyDown(with: event)
    }

    // MARK: Inline formatting (⌘B, ⌘I, ⌘E, ⇧⌘X, ⌘K via the Format menu)

    @objc func toggleBold(_ sender: Any?) { toggle(.bold) }
    @objc func toggleItalic(_ sender: Any?) { toggle(.italic) }
    @objc func toggleCode(_ sender: Any?) { toggle(.code) }
    @objc func toggleStrike(_ sender: Any?) { toggle(.strike) }
    @objc func toggleLink(_ sender: Any?) { toggle(.link) }

    private func toggle(_ style: InlineStyle) {
        guard !isTitle, blockKind.hasInlineMarkdown, isEditable else { NSSound.beep(); return }
        var url: String?
        if style == .link, let s = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           s.hasPrefix("http://") || s.hasPrefix("https://"), !s.contains(" ") {
            url = s
        }
        applyEdit(InlineFormat.toggle(style, in: string, selection: selectedRange(), linkURL: url))
    }

    /// Replaces only the part of the text that changed (so undo and the spell checker stay sane).
    func applyEdit(_ edit: TextEdit) {
        let old = string as NSString
        let new = edit.text as NSString
        var prefix = 0
        let maxPrefix = min(old.length, new.length)
        while prefix < maxPrefix, old.character(at: prefix) == new.character(at: prefix) { prefix += 1 }
        var suffix = 0
        let maxSuffix = min(old.length, new.length) - prefix
        while suffix < maxSuffix, old.character(at: old.length - 1 - suffix) == new.character(at: new.length - 1 - suffix) { suffix += 1 }
        let oldRange = NSRange(location: prefix, length: old.length - prefix - suffix)
        let replacement = new.substring(with: NSRange(location: prefix, length: new.length - prefix - suffix))
        if shouldChangeText(in: oldRange, replacementString: replacement) {
            textStorage?.replaceCharacters(in: oldRange, with: replacement)
            didChangeText()
        }
        setSelectedRange(NSRange(location: min(edit.selection.location, new.length), length: min(edit.selection.length, new.length - min(edit.selection.location, new.length))))
        restyle()
    }

    // MARK: Paste

    override func paste(_ sender: Any?) {
        guard let s = NSPasteboard.general.string(forType: .string) else { return }
        if !isTitle, let editor, let id = blockID, editor.handlePaste(id, selection: selectedRange(), string: s) { return }
        let text = isTitle ? s.replacingOccurrences(of: "\n", with: " ") : s
        if shouldChangeText(in: selectedRange(), replacementString: text) {
            insertText(text, replacementRange: selectedRange())
        }
    }

    override func pasteAsPlainText(_ sender: Any?) { paste(sender) }
    override func pasteAsRichText(_ sender: Any?) { paste(sender) }

    // MARK: Links

    override func mouseDown(with event: NSEvent) {
        if let url = linkURL(at: event), !isTitle {
            if InlineMarkdown.pageID(fromURL: url) != nil || event.modifierFlags.contains(.command) {
                editor?.openLink(url)
                return
            }
        }
        super.mouseDown(with: event)
    }

    private func linkURL(at event: NSEvent) -> String? {
        guard let lm = layoutManager, let tc = textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        let p = convert(event.locationInWindow, from: nil)
        let point = NSPoint(x: p.x - textContainerOrigin.x, y: p.y - textContainerOrigin.y)
        var fraction: CGFloat = 0
        let idx = lm.characterIndex(for: point, in: tc, fractionOfDistanceBetweenInsertionPoints: &fraction)
        guard idx < storage.length else { return nil }
        let glyphRect = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: NSRange(location: idx, length: 1), actualCharacterRange: nil), in: tc)
        guard glyphRect.insetBy(dx: -1, dy: -1).contains(point) else { return nil }
        return storage.attribute(.noteLink, at: idx, effectiveRange: nil) as? String
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard !isTitle, let storage = textStorage, storage.length > 0, let lm = layoutManager, let tc = textContainer else { return }
        storage.enumerateAttribute(.noteLink, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard value != nil else { return }
            let rect = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: tc)
            addCursorRect(rect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y), cursor: .pointingHand)
        }
    }
}
