import Foundation

// Markdown subset of CONTRACT §3: parser and serializer.
//
// A page is a flat list of `Block`s. List nesting is a per-block `indent` (depth), not a tree: it is
// what an editor needs, and it serializes with the canonical per-parent offsets (2 spaces under a
// bullet or to-do, 3 under a numbered item).

public enum CalloutKind: String, CaseIterable, Sendable, Hashable {
    case note = "NOTE", tip = "TIP", important = "IMPORTANT", warning = "WARNING", caution = "CAUTION"

    public var title: String { rawValue.capitalized }
}

public enum BlockKind: Hashable, Sendable {
    case paragraph
    case heading(Int)  // 1...3
    case bullet
    case numbered
    case todo(checked: Bool)
    case quote
    case callout(CalloutKind)
    case code(language: String)
    case divider
    /// `text` holds the raw `![alt](url)` line (display only in v1).
    case image
    /// `text` holds the raw pipe-table lines (display/edit as raw text in v1).
    case table

    public var isListItem: Bool {
        switch self {
        case .bullet, .numbered, .todo: return true
        default: return false
        }
    }

    /// The block's text is Markdown with inline formatting.
    public var hasInlineMarkdown: Bool {
        switch self {
        case .paragraph, .heading, .bullet, .numbered, .todo, .quote, .callout: return true
        case .code, .divider, .image, .table: return false
        }
    }

    /// The block carries text the user types (as opposed to a divider).
    public var hasText: Bool { self != .divider }

    /// Children of this list item are indented by this many spaces (CONTRACT §3). For numbered items
    /// this is the width of a one-digit marker; the serializer widens it for `10.` and up.
    var childOffset: Int {
        switch self {
        case .numbered: return 3
        default: return 2
        }
    }
}

public struct Block: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var kind: BlockKind
    /// Inline Markdown source of the block (code: the code; quote/callout: lines without `> `).
    public var text: String
    /// List nesting depth (0 = top level). Always 0 for non-list blocks.
    public var indent: Int
    /// A list item that follows another list item with a blank line in between ("loose" spacing). The
    /// canonical form separates consecutive list items by a single newline; this flag keeps the
    /// blank line when the source had one (fixture `01-blocks.md` puts a blank line between a
    /// bulleted and a numbered list, `04-mixed-lists.md` does not).
    public var blankLineBefore: Bool

    public init(id: UUID = UUID(), kind: BlockKind = .paragraph, text: String = "", indent: Int = 0, blankLineBefore: Bool = false) {
        self.id = id
        self.kind = kind
        self.text = text
        self.indent = kind.isListItem ? indent : 0
        self.blankLineBefore = kind.isListItem ? blankLineBefore : false
    }

    /// Same kind, text and indent (ignores identity). Handy in tests.
    public func sameContent(as other: Block) -> Bool {
        kind == other.kind && text == other.text && indent == other.indent && blankLineBefore == other.blankLineBefore
    }

    public var isEmptyParagraph: Bool {
        kind == .paragraph && text.allSatisfy { $0 == " " || $0 == "\t" || $0 == "\n" }
    }
}

public enum Markdown {
    public static let maxIndent = 8

    // MARK: Parse

    public static func parse(_ source: String) -> [Block] {
        var s = source
        if s.utf8.contains(13) {  // "\r\n" is a single Character in Swift, so test the bytes
            s = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        }
        if s.isEmpty { return [] }
        var lines = s.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }

        var blocks: [Block] = []
        var i = 0
        var listStack: [Int] = []  // leading-space count of each open list item
        var sawBlank = false
        var prevWasList = false

        func isBlank(_ l: String) -> Bool { l.allSatisfy { $0 == " " || $0 == "\t" } }

        while i < lines.count {
            let line = lines[i]
            if isBlank(line) { sawBlank = true; i += 1; continue }
            defer { sawBlank = false; prevWasList = blocks.last?.kind.isListItem ?? false }

            // Fenced code
            if let fence = fenceOpen(line) {
                listStack.removeAll()
                var body: [String] = []
                i += 1
                while i < lines.count {
                    if isFenceClose(lines[i], count: fence.count) { i += 1; break }
                    body.append(lines[i])
                    i += 1
                }
                blocks.append(Block(kind: .code(language: fence.language), text: body.joined(separator: "\n")))
                continue
            }

            // Heading
            if let h = heading(line) {
                listStack.removeAll()
                blocks.append(Block(kind: .heading(h.level), text: h.text))
                i += 1
                continue
            }

            // Divider
            if isDivider(line) {
                listStack.removeAll()
                blocks.append(Block(kind: .divider))
                i += 1
                continue
            }

            // List item
            if let item = listItem(line) {
                while let top = listStack.last, item.spaces <= top { listStack.removeLast() }
                let depth = min(listStack.count, maxIndent)
                listStack.append(item.spaces)
                var textLines = [item.text]
                i += 1
                // Indented continuation lines (soft breaks inside the item).
                while i < lines.count {
                    let l = lines[i]
                    if isBlank(l) || startsBlock(l, interrupting: false) { break }
                    let lead = leadingSpaces(l)
                    guard lead > item.spaces else { break }
                    let strip = min(lead, item.spaces + (item.number.map { String($0).count + 2 } ?? 2))
                    textLines.append(dropColumns(l, strip))
                    i += 1
                }
                blocks.append(Block(kind: item.kind, text: textLines.joined(separator: "\n"), indent: depth,
                                    blankLineBefore: sawBlank && prevWasList))
                continue
            }

            listStack.removeAll()

            // Quote / callout
            if line.hasPrefix(">") {
                var qlines: [String] = []
                while i < lines.count, lines[i].hasPrefix(">") {
                    var l = String(lines[i].dropFirst())
                    if l.hasPrefix(" ") { l.removeFirst() }
                    qlines.append(l)
                    i += 1
                }
                if let first = qlines.first, let kind = calloutKind(first) {
                    blocks.append(Block(kind: .callout(kind), text: qlines.dropFirst().joined(separator: "\n")))
                } else {
                    blocks.append(Block(kind: .quote, text: qlines.joined(separator: "\n")))
                }
                continue
            }

            // Image on its own line
            if isImageLine(line) {
                blocks.append(Block(kind: .image, text: line.trimmingTrailingWhitespace()))
                i += 1
                continue
            }

            // Table (raw)
            if line.hasPrefix("|") {
                var rows: [String] = []
                while i < lines.count, lines[i].hasPrefix("|") {
                    rows.append(lines[i].trimmingTrailingWhitespace())
                    i += 1
                }
                blocks.append(Block(kind: .table, text: rows.joined(separator: "\n")))
                continue
            }

            // Paragraph: consecutive non-blank lines, until something that starts a block.
            var plines = [line]
            i += 1
            while i < lines.count {
                let l = lines[i]
                if isBlank(l) || startsBlock(l, interrupting: true) { break }
                plines.append(l)
                i += 1
            }
            blocks.append(Block(kind: .paragraph, text: plines.joined(separator: "\n")))
        }
        return blocks
    }

    // MARK: Serialize

    public static func serialize(_ blocks: [Block]) -> String {
        var out = ""
        var prevWasList = false
        var first = true
        var counters: [Int] = []
        var widths: [Int] = []  // child offset contributed by each open ancestor
        var prevDepth = -1

        for b in blocks {
            if b.isEmptyParagraph { continue }
            let isList = b.kind.isListItem
            if !first { out += (prevWasList && isList && !b.blankLineBefore) ? "\n" : "\n\n" }
            first = false

            if isList {
                let depth = max(0, min(b.indent, prevWasList ? prevDepth + 1 : 0, maxIndent))
                if counters.count > depth + 1 { counters.removeLast(counters.count - depth - 1) }
                if widths.count > depth { widths.removeLast(widths.count - depth) }
                while counters.count <= depth { counters.append(0) }
                let pad = String(repeating: " ", count: widths.reduce(0, +))
                prevDepth = depth

                let marker: String
                var childWidth = 2
                switch b.kind {
                case .bullet:
                    counters[depth] = 0
                    marker = "-"
                case .todo(let checked):
                    counters[depth] = 0
                    marker = checked ? "- [x]" : "- [ ]"
                case .numbered:
                    // A blank line before a numbered item starts a new run (CONTRACT §3).
                    if b.blankLineBefore && prevWasList { counters[depth] = 0 }
                    counters[depth] += 1
                    marker = "\(counters[depth])."
                    childWidth = String(counters[depth]).count + 2  // 3 under 1.–9., 4 under 10.–99.
                default:
                    marker = "-"
                }
                widths.append(childWidth)
                let lines = b.text.components(separatedBy: "\n")
                let contPad = pad + String(repeating: " ", count: childWidth)
                var rendered = pad + marker + (lines[0].isEmpty ? "" : " " + lines[0]).trimmingTrailingWhitespace()
                for l in lines.dropFirst() {
                    rendered += "\n" + (l.isEmpty ? "" : contPad + l).trimmingTrailingWhitespace()
                }
                out += rendered
            } else {
                counters.removeAll()
                widths.removeAll()
                prevDepth = -1
                out += render(b)
            }
            prevWasList = isList
        }
        if !out.isEmpty { out += "\n" }
        return out
    }

    private static func render(_ b: Block) -> String {
        switch b.kind {
        case .paragraph:
            return b.text.components(separatedBy: "\n").map { $0.trimmingTrailingWhitespace() }.joined(separator: "\n")
        case .heading(let level):
            let hashes = String(repeating: "#", count: max(1, min(3, level)))
            let t = b.text.replacingOccurrences(of: "\n", with: " ").trimmingTrailingWhitespace()
            return t.isEmpty ? hashes : hashes + " " + t
        case .quote:
            return quoteLines(b.text).joined(separator: "\n")
        case .callout(let k):
            let body = b.text.allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\n" }) ? [] : quoteLines(b.text)
            return (["> [!\(k.rawValue)]"] + body).joined(separator: "\n")
        case .code(let language):
            var longest = 0
            for l in b.text.components(separatedBy: "\n") {
                let run = l.prefix(while: { $0 == "`" }).count
                if run >= 3 { longest = max(longest, run) }
            }
            let fence = String(repeating: "`", count: max(3, longest + 1))
            return fence + language + "\n" + (b.text.isEmpty ? "" : b.text + "\n") + fence
        case .divider:
            return "---"
        case .image, .table:
            return b.text.components(separatedBy: "\n").map { $0.trimmingTrailingWhitespace() }.joined(separator: "\n")
        case .bullet, .numbered, .todo:
            return b.text  // handled by the list path
        }
    }

    private static func quoteLines(_ text: String) -> [String] {
        text.components(separatedBy: "\n").map { $0.isEmpty ? ">" : ("> " + $0).trimmingTrailingWhitespace() }
    }

    // MARK: Numbering (shared with the editor)

    /// The number to show next to each numbered item (nil for other blocks). Same rule as the
    /// serializer: numbers restart after any non-numbered sibling, after a blank line, and inside each
    /// new parent.
    public static func numberLabels(_ blocks: [Block]) -> [Int?] {
        var labels = [Int?](repeating: nil, count: blocks.count)
        var counters: [Int] = []
        var prevWasList = false
        var prevDepth = -1
        for (idx, b) in blocks.enumerated() {
            if b.isEmptyParagraph { continue }  // not serialized, so transparent to numbering
            guard b.kind.isListItem else {
                counters.removeAll()
                prevWasList = false
                prevDepth = -1
                continue
            }
            let depth = max(0, min(b.indent, prevWasList ? prevDepth + 1 : 0, maxIndent))
            if counters.count > depth + 1 { counters.removeLast(counters.count - depth - 1) }
            while counters.count <= depth { counters.append(0) }
            if b.kind == .numbered {
                if b.blankLineBefore && prevWasList { counters[depth] = 0 }
                counters[depth] += 1
                labels[idx] = counters[depth]
            } else {
                counters[depth] = 0
            }
            prevWasList = true
            prevDepth = depth
        }
        return labels
    }

    // MARK: Line classification

    struct Fence { var count: Int; var language: String }

    static func fenceOpen(_ line: String) -> Fence? {
        let ticks = line.prefix(while: { $0 == "`" }).count
        guard ticks >= 3 else { return nil }
        let info = String(line.dropFirst(ticks))
        if info.contains("`") { return nil }
        return Fence(count: ticks, language: info.trimmingCharacters(in: .whitespaces))
    }

    static func isFenceClose(_ line: String, count: Int) -> Bool {
        let t = line.trimmingTrailingWhitespace()
        guard t.count >= count else { return false }
        return t.allSatisfy { $0 == "`" }
    }

    static func heading(_ line: String) -> (level: Int, text: String)? {
        let hashes = line.prefix(while: { $0 == "#" }).count
        guard hashes >= 1, hashes <= 3 else { return nil }
        let rest = line.dropFirst(hashes)
        if rest.isEmpty { return (hashes, "") }
        guard rest.first == " " else { return nil }
        return (hashes, String(rest.dropFirst()))
    }

    static func isDivider(_ line: String) -> Bool { line.trimmingTrailingWhitespace() == "---" }

    static func leadingSpaces(_ line: String) -> Int {
        var n = 0
        for ch in line {
            if ch == " " { n += 1 } else if ch == "\t" { n += 4 } else { break }
        }
        return n
    }

    /// Removes up to `columns` columns of leading whitespace (a tab counts as 4).
    static func dropColumns(_ line: String, _ columns: Int) -> String {
        var cols = 0
        var idx = line.startIndex
        while idx < line.endIndex, cols < columns {
            if line[idx] == " " { cols += 1 } else if line[idx] == "\t" { cols += 4 } else { break }
            idx = line.index(after: idx)
        }
        return String(line[idx...])
    }

    struct ListLine { var spaces: Int; var kind: BlockKind; var text: String; var number: Int? }

    static func listItem(_ line: String) -> ListLine? {
        let spaces = leadingSpaces(line)
        var rest = Substring(line.drop(while: { $0 == " " || $0 == "\t" }))
        func afterMarker(_ s: Substring) -> String {
            // One separating space is part of the marker; the rest is text.
            s.hasPrefix(" ") ? String(s.dropFirst()) : String(s)
        }
        if rest.hasPrefix("- [ ]") && (rest.count == 5 || rest[rest.index(rest.startIndex, offsetBy: 5)] == " ") {
            return ListLine(spaces: spaces, kind: .todo(checked: false), text: afterMarker(rest.dropFirst(5)), number: nil)
        }
        if rest.hasPrefix("- [x]") || rest.hasPrefix("- [X]"),
           rest.count == 5 || rest[rest.index(rest.startIndex, offsetBy: 5)] == " " {
            return ListLine(spaces: spaces, kind: .todo(checked: true), text: afterMarker(rest.dropFirst(5)), number: nil)
        }
        if rest == "-" { return ListLine(spaces: spaces, kind: .bullet, text: "", number: nil) }
        if rest.hasPrefix("- ") {
            rest = rest.dropFirst(2)
            return ListLine(spaces: spaces, kind: .bullet, text: String(rest), number: nil)
        }
        let digits = rest.prefix(while: { $0.isASCII && $0.isNumber })
        if !digits.isEmpty, digits.count <= 9 {
            let after = rest.dropFirst(digits.count)
            if after == "." { return ListLine(spaces: spaces, kind: .numbered, text: "", number: Int(digits)) }
            if after.hasPrefix(". ") {
                return ListLine(spaces: spaces, kind: .numbered, text: String(after.dropFirst(2)), number: Int(digits))
            }
        }
        return nil
    }

    static func calloutKind(_ line: String) -> CalloutKind? {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("[!"), t.hasSuffix("]") else { return nil }
        let name = String(t.dropFirst(2).dropLast()).uppercased()
        return CalloutKind(rawValue: name)
    }

    static func isImageLine(_ line: String) -> Bool {
        let t = line.trimmingTrailingWhitespace()
        guard t.hasPrefix("!["), t.hasSuffix(")"), let mid = t.range(of: "](") else { return false }
        let alt = t[t.index(t.startIndex, offsetBy: 2)..<mid.lowerBound]
        let url = t[mid.upperBound..<t.index(before: t.endIndex)]
        return !alt.contains("]") && !url.contains(")") && !url.contains(" ") && !url.isEmpty
    }

    /// Does `line` begin a new block? `interrupting` = while inside a paragraph (stricter).
    static func startsBlock(_ line: String, interrupting: Bool) -> Bool {
        if fenceOpen(line) != nil || heading(line) != nil || isDivider(line) || line.hasPrefix(">") { return true }
        if let item = listItem(line) {
            if interrupting {
                if item.spaces >= 4 { return false }
                if item.kind == .numbered { return item.number == 1 }
            }
            return true
        }
        if !interrupting { return isImageLine(line) || line.hasPrefix("|") }
        return false
    }
}

extension String {
    func trimmingTrailingWhitespace() -> String {
        var end = endIndex
        while end > startIndex {
            let p = index(before: end)
            if self[p] == " " || self[p] == "\t" { end = p } else { break }
        }
        return String(self[..<end])
    }
}
