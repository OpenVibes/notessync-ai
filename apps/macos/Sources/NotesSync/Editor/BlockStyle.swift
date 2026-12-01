import AppKit
import NotesSyncCore

extension NSAttributedString.Key {
    /// The URL of a link span (our own key: NSTextView's `.link` would open links on click while editing).
    static let noteLink = NSAttributedString.Key("notessync.link")
}

enum BlockStyle {
    static func baseFont(for kind: BlockKind) -> NSFont {
        switch kind {
        case .heading(1): return .systemFont(ofSize: 30, weight: .bold)
        case .heading(2): return .systemFont(ofSize: 24, weight: .semibold)
        case .heading: return .systemFont(ofSize: 19, weight: .semibold)
        case .code: return .monospacedSystemFont(ofSize: 13.5, weight: .regular)
        case .image, .table: return .monospacedSystemFont(ofSize: 12.5, weight: .regular)
        case .quote: return .systemFont(ofSize: 16.5)
        default: return .systemFont(ofSize: Theme.bodySize)
        }
    }

    static func lineSpacing(for kind: BlockKind) -> CGFloat {
        switch kind {
        case .heading(1): return 3
        case .heading: return 3
        case .code, .image, .table: return 3
        default: return 4
        }
    }

    static func paragraphStyle(for kind: BlockKind) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = lineSpacing(for: kind)
        p.lineBreakMode = .byWordWrapping
        p.paragraphSpacing = 0
        return p
    }

    static func title() -> [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 2
        return [.font: NSFont.systemFont(ofSize: 40, weight: .bold), .foregroundColor: NSColor.labelColor, .paragraphStyle: p]
    }

    static func attributes(for kind: BlockKind) -> [NSAttributedString.Key: Any] {
        var a: [NSAttributedString.Key: Any] = [
            .font: baseFont(for: kind),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraphStyle(for: kind),
        ]
        switch kind {
        case .todo(let checked) where checked:
            a[.foregroundColor] = NSColor.secondaryLabelColor
            a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            a[.strikethroughColor] = NSColor.tertiaryLabelColor
        case .code:
            a[.foregroundColor] = NSColor.labelColor
        case .image, .table:
            a[.foregroundColor] = NSColor.secondaryLabelColor
        default: break
        }
        return a
    }

    static func placeholder(for kind: BlockKind, onlyBlock: Bool) -> String {
        switch kind {
        case .heading(let n): return "Heading \(n)"
        case .bullet, .numbered: return "List"
        case .todo: return "To-do"
        case .quote: return "Quote"
        case .callout: return "Callout"
        case .code: return "Code"
        case .paragraph: return onlyBlock ? "Start writing, or press / for commands" : "Type / for commands"
        default: return ""
        }
    }

    // MARK: Inline spans

    static func markerAttributes(hidden: Bool) -> [NSAttributedString.Key: Any] {
        hidden
            ? [.foregroundColor: NSColor.clear, .font: NSFont.systemFont(ofSize: 0.1), .underlineStyle: 0, .strikethroughStyle: 0]
            : [.foregroundColor: Theme.marker]
    }

    /// Applies one span's look on top of the base attributes. `hideMarkers` hides the `**`, `[`, `](url)`…
    /// when the caret is elsewhere (they come back as soon as the caret touches the span).
    @MainActor
    static func apply(_ span: InlineSpan, to storage: NSTextStorage, hideMarkers: Bool) {
        let content = span.content
        func convertFonts(_ trait: NSFontTraitMask) {
            storage.enumerateAttribute(.font, in: content) { value, range, _ in
                guard let font = value as? NSFont else { return }
                let converted = NSFontManager.shared.convert(font, toHaveTrait: trait)
                storage.addAttribute(.font, value: converted, range: range)
            }
        }
        switch span.kind {
        case .bold:
            convertFonts(.boldFontMask)
        case .italic:
            convertFonts(.italicFontMask)
        case .strike:
            storage.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue, .strikethroughColor: NSColor.secondaryLabelColor], range: content)
        case .code:
            let size = max(12, ((storage.attribute(.font, at: content.location, effectiveRange: nil) as? NSFont)?.pointSize ?? 16) - 1.5)
            storage.addAttributes([
                .font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular),
                .backgroundColor: Theme.inlineCodeBackground,
                .foregroundColor: Theme.inlineCodeText,
            ], range: content)
        case .link(let url):
            storage.addAttributes([
                .foregroundColor: Theme.accentNS,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
                .underlineColor: Theme.accentNS.withAlphaComponent(0.45),
                .noteLink: url,
            ], range: content)
        }
        let markers = markerAttributes(hidden: hideMarkers)
        if span.open.length > 0 { storage.addAttributes(markers, range: span.open) }
        if span.close.length > 0 { storage.addAttributes(markers, range: span.close) }
    }
}
