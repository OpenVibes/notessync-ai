import Foundation

/// A styled run found in a block's inline Markdown. All ranges are UTF-16 based (`NSRange`) so the
/// editor can apply them to an `NSTextStorage` directly. The editor keeps the source text exactly
/// as typed and only *styles* it, so inline Markdown always round-trips byte for byte.
public struct InlineSpan: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case bold, italic, strike, code
        case link(String)
    }

    public var kind: Kind
    /// The whole span including markers.
    public var range: NSRange
    public var open: NSRange
    public var close: NSRange
    public var content: NSRange

    public var isPageLink: Bool {
        if case let .link(url) = kind { return InlineMarkdown.pageID(fromURL: url) != nil }
        return false
    }
}

public enum InlineMarkdown {
    public static let maxDepth = 6

    public static func pageID(fromURL url: String) -> String? {
        let prefix = "page://"
        guard url.lowercased().hasPrefix(prefix) else { return nil }
        var id = String(url.dropFirst(prefix.count))
        while id.hasSuffix("/") { id.removeLast() }
        return id.isEmpty ? nil : id.lowercased()
    }

    public static func pageLink(title: String, id: String) -> String {
        let safe = title.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
        return "[\(safe.isEmpty ? "Untitled" : safe)](page://\(id))"
    }

    /// Every styled span in `text`, outer spans before the spans nested in them.
    public static func spans(in text: String) -> [InlineSpan] {
        var parser = Parser(u: Array(text.utf16))
        parser.parse(0, parser.u.count, depth: 0)
        return parser.out
    }

    // MARK: - Parser

    private struct Parser {
        let u: [UInt16]
        var out: [InlineSpan] = []

        init(u: [UInt16]) { self.u = u }

        static let star: UInt16 = 42, tilde: UInt16 = 126, tick: UInt16 = 96, lbr: UInt16 = 91, rbr: UInt16 = 93
        static let lpar: UInt16 = 40, rpar: UInt16 = 41, bslash: UInt16 = 92, space: UInt16 = 32

        func isSpace(_ c: UInt16) -> Bool { c == 32 || c == 9 || c == 10 || c == 13 }

        func run(_ ch: UInt16, at i: Int, hi: Int) -> Int {
            var n = 0
            while i + n < hi, u[i + n] == ch { n += 1 }
            return n
        }

        /// End (exclusive) of a code span starting at `i` (backtick run), or nil.
        func codeEnd(at i: Int, hi: Int) -> (open: Int, closeStart: Int, end: Int)? {
            let n = run(Parser.tick, at: i, hi: hi)
            var j = i + n
            while j < hi {
                if u[j] == Parser.tick {
                    let m = run(Parser.tick, at: j, hi: hi)
                    if m == n { return (n, j, j + n) }
                    j += m
                } else {
                    j += 1
                }
            }
            return nil
        }

        /// `[text](url)` starting at `i`: (index of `]`, end exclusive, url).
        func linkAt(_ i: Int, hi: Int) -> (rb: Int, end: Int, url: String)? {
            guard u[i] == Parser.lbr else { return nil }
            var depth = 1
            var j = i + 1
            while j < hi {
                let c = u[j]
                if c == Parser.bslash { j += 2; continue }
                if c == Parser.tick, let code = codeEnd(at: j, hi: hi) { j = code.end; continue }
                if c == Parser.lbr { depth += 1 }
                if c == Parser.rbr {
                    depth -= 1
                    if depth == 0 { break }
                }
                j += 1
            }
            guard j < hi, depth == 0, j + 1 < hi, u[j + 1] == Parser.lpar else { return nil }
            var k = j + 2
            var pdepth = 1
            while k < hi {
                let c = u[k]
                if c == 10 { return nil }
                if c == Parser.lpar { pdepth += 1 }
                if c == Parser.rpar {
                    pdepth -= 1
                    if pdepth == 0 { break }
                }
                k += 1
            }
            guard k < hi, pdepth == 0 else { return nil }
            let inner = String(decoding: u[(j + 2)..<k], as: UTF16.self).trimmingCharacters(in: .whitespaces)
            let url = inner.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
            guard !url.isEmpty else { return nil }
            return (j, k + 1, url)
        }

        /// Closing run for `**` / `~~` / `*` starting the search at `from`.
        func closer(for ch: UInt16, length: Int, from: Int, hi: Int, openEnd: Int) -> (start: Int, end: Int)? {
            var j = from
            while j < hi {
                let c = u[j]
                if c == Parser.bslash { j += 2; continue }
                if c == Parser.tick, let code = codeEnd(at: j, hi: hi) { j = code.end; continue }
                if c == ch {
                    let m = run(ch, at: j, hi: hi)
                    let prevOK = j > openEnd && !isSpace(u[j - 1])
                    if prevOK {
                        if length == 1 {
                            if m == 1 { return (j, j + 1) }
                            if m % 2 == 1 { return (j + m - 1, j + m) }
                        } else if m >= length {
                            return (j + m - length, j + m)
                        }
                    }
                    j += m
                    continue
                }
                j += 1
            }
            return nil
        }

        mutating func emit(_ kind: InlineSpan.Kind, open: Range<Int>, close: Range<Int>) {
            out.append(
                InlineSpan(
                    kind: kind,
                    range: NSRange(location: open.lowerBound, length: close.upperBound - open.lowerBound),
                    open: NSRange(location: open.lowerBound, length: open.count),
                    close: NSRange(location: close.lowerBound, length: close.count),
                    content: NSRange(location: open.upperBound, length: close.lowerBound - open.upperBound)
                ))
        }

        mutating func parse(_ lo: Int, _ hi: Int, depth: Int) {
            guard depth <= InlineMarkdown.maxDepth else { return }
            var i = lo
            while i < hi {
                let c = u[i]
                switch c {
                case Parser.bslash:
                    i += 2
                case Parser.tick:
                    if let code = codeEnd(at: i, hi: hi) {
                        emit(.code, open: i..<(i + code.open), close: code.closeStart..<code.end)
                        i = code.end
                    } else {
                        i += run(Parser.tick, at: i, hi: hi)
                    }
                case Parser.lbr:
                    if let link = linkAt(i, hi: hi) {
                        emit(.link(link.url), open: i..<(i + 1), close: link.rb..<link.end)
                        parse(i + 1, link.rb, depth: depth + 1)
                        i = link.end
                    } else {
                        i += 1
                    }
                case Parser.tilde:
                    let n = run(Parser.tilde, at: i, hi: hi)
                    if n >= 2, i + 2 < hi, !isSpace(u[i + 2]),
                       let cl = closer(for: Parser.tilde, length: 2, from: i + 2, hi: hi, openEnd: i + 2) {
                        emit(.strike, open: i..<(i + 2), close: cl.start..<cl.end)
                        parse(i + 2, cl.start, depth: depth + 1)
                        i = cl.end
                    } else {
                        i += n
                    }
                case Parser.star:
                    let n = run(Parser.star, at: i, hi: hi)
                    guard i + n < hi, !isSpace(u[i + n]) else { i += n; continue }
                    if n >= 3,
                       let cl = closer(for: Parser.star, length: 3, from: i + 3, hi: hi, openEnd: i + 3) {
                        // ***text***: italic around bold
                        emit(.italic, open: i..<(i + 1), close: (cl.end - 1)..<cl.end)
                        emit(.bold, open: (i + 1)..<(i + 3), close: cl.start..<(cl.start + 2))
                        parse(i + 3, cl.start, depth: depth + 1)
                        i = cl.end
                    } else if n >= 2,
                              let cl = closer(for: Parser.star, length: 2, from: i + 2, hi: hi, openEnd: i + 2) {
                        emit(.bold, open: i..<(i + 2), close: cl.start..<cl.end)
                        parse(i + 2, cl.start, depth: depth + 1)
                        i = cl.end
                    } else if let cl = closer(for: Parser.star, length: 1, from: i + 1, hi: hi, openEnd: i + 1) {
                        emit(.italic, open: i..<(i + 1), close: cl.start..<cl.end)
                        parse(i + 1, cl.start, depth: depth + 1)
                        i = cl.end
                    } else {
                        i += n
                    }
                default:
                    i += 1
                }
            }
        }
    }
}

// MARK: - Toggle formatting on a selection

public enum InlineStyle: Sendable {
    case bold, italic, code, strike, link

    var marker: String {
        switch self {
        case .bold: return "**"
        case .italic: return "*"
        case .code: return "`"
        case .strike: return "~~"
        case .link: return ""
        }
    }

    func matches(_ k: InlineSpan.Kind) -> Bool {
        switch (self, k) {
        case (.bold, .bold), (.italic, .italic), (.code, .code), (.strike, .strike): return true
        case (.link, .link): return true
        default: return false
        }
    }
}

public struct TextEdit: Equatable, Sendable {
    public var text: String
    public var selection: NSRange
}

public enum InlineFormat {
    /// ⌘B / ⌘I / ⌘E / ⇧⌘X / ⌘K: wrap the selection in the style's markers, or unwrap it when it is
    /// already styled. With an empty selection inside a styled span the span is unwrapped; otherwise
    /// an empty marker pair is inserted with the caret between.
    public static func toggle(_ style: InlineStyle, in text: String, selection: NSRange, linkURL: String? = nil) -> TextEdit {
        let ns = text as NSString
        let sel = NSRange(location: min(selection.location, ns.length), length: min(selection.length, max(0, ns.length - selection.location)))
        let spans = InlineMarkdown.spans(in: text)

        // Unwrap: the selection sits inside (or is) a span of this style.
        let candidates = spans.filter { style.matches($0.kind) }
        let hit = candidates.last { span in
            if sel.length == 0 {
                return span.content.length > 0 && sel.location >= span.content.location
                    && sel.location <= NSMaxRange(span.content)
            }
            return sel.location >= span.range.location && NSMaxRange(sel) <= NSMaxRange(span.range)
        }
        if let span = hit {
            let inner = ns.substring(with: span.content)
            let out = ns.replacingCharacters(in: span.range, with: inner)
            var newSel: NSRange
            if sel.length == 0 {
                newSel = NSRange(location: span.range.location + max(0, sel.location - span.content.location), length: 0)
            } else {
                newSel = NSRange(location: span.range.location, length: (inner as NSString).length)
            }
            return TextEdit(text: out, selection: newSel)
        }

        if style == .link {
            let label = sel.length > 0 ? ns.substring(with: sel) : "link"
            let url = linkURL ?? ""
            let replacement = "[\(label)](\(url))"
            let out = ns.replacingCharacters(in: sel, with: replacement)
            let base = sel.location
            if url.isEmpty {
                // Caret between the parentheses so the user can type the address.
                return TextEdit(text: out, selection: NSRange(location: base + (label as NSString).length + 3, length: 0))
            }
            return TextEdit(text: out, selection: NSRange(location: base + 1, length: (label as NSString).length))
        }

        let m = style.marker
        let mLen = (m as NSString).length
        if sel.length == 0 {
            let out = ns.replacingCharacters(in: sel, with: m + m)
            return TextEdit(text: out, selection: NSRange(location: sel.location + mLen, length: 0))
        }
        // Whitespace stays outside the markers (`** a **` would not render).
        var inner = sel
        while inner.length > 0, isSpace(ns.character(at: inner.location)) { inner.location += 1; inner.length -= 1 }
        while inner.length > 0, isSpace(ns.character(at: NSMaxRange(inner) - 1)) { inner.length -= 1 }
        if inner.length == 0 { inner = sel }
        let body = ns.substring(with: inner)
        let out = ns.replacingCharacters(in: inner, with: m + body + m)
        return TextEdit(text: out, selection: NSRange(location: inner.location + mLen, length: inner.length))
    }

    private static func isSpace(_ c: unichar) -> Bool { c == 32 || c == 9 || c == 10 }
}
