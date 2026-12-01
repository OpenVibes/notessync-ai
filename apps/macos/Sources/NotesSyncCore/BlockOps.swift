import Foundation

/// Where the caret goes after an editing operation (UTF-16 offset inside the block).
public struct EditorCaret: Equatable, Sendable {
    public var index: Int
    public var offset: Int
    public init(index: Int, offset: Int) {
        self.index = index
        self.offset = offset
    }
}

/// Pure editing operations on a block list: everything the block editor does that is not drawing.
public enum BlockOps {
    public enum ReturnOutcome: Equatable, Sendable {
        /// Let the text view insert a soft newline inside the block.
        case insertNewline
        case changed(EditorCaret)
    }

    // MARK: Return

    public static func returnKey(_ blocks: inout [Block], index: Int, selection: NSRange) -> ReturnOutcome {
        guard blocks.indices.contains(index) else { return .insertNewline }
        var b = blocks[index]
        var ns = b.text as NSString
        let caret = min(selection.location, ns.length)
        if selection.length > 0 {
            let r = NSRange(location: caret, length: min(selection.length, ns.length - caret))
            b.text = ns.replacingCharacters(in: r, with: "")
            ns = b.text as NSString
        }
        blocks[index] = b
        let before = ns.substring(to: caret)
        let after = ns.substring(from: caret)

        switch b.kind {
        case .code:
            return .insertNewline

        case .quote, .callout, .table:
            if caret == ns.length, b.text.hasSuffix("\n") {
                blocks[index].text = String(b.text.dropLast())
                blocks.insert(Block(), at: index + 1)
                return .changed(EditorCaret(index: index + 1, offset: 0))
            }
            if case .table = b.kind { return .insertNewline }
            return .insertNewline

        case .divider, .image:
            blocks.insert(Block(), at: index + 1)
            return .changed(EditorCaret(index: index + 1, offset: 0))

        case .paragraph:
            if before.hasPrefix("```"), after.isEmpty, !before.dropFirst(3).contains("`") {
                blocks[index] = Block(id: b.id, kind: .code(language: before.dropFirst(3).trimmingCharacters(in: .whitespaces)), text: "")
                return .changed(EditorCaret(index: index, offset: 0))
            }
            let (first, second) = splitText(b.text, at: caret)
            blocks[index].text = first
            blocks.insert(Block(kind: .paragraph, text: second), at: index + 1)
            return .changed(EditorCaret(index: index + 1, offset: 0))

        case .heading:
            let (first, second) = splitText(b.text, at: caret)
            blocks[index].text = first
            blocks.insert(Block(kind: .paragraph, text: second), at: index + 1)
            return .changed(EditorCaret(index: index + 1, offset: 0))

        case .bullet, .numbered, .todo:
            if b.text.isEmpty {
                if b.indent > 0 {
                    shiftSubtree(&blocks, from: index, by: -1)
                } else {
                    blocks[index].kind = .paragraph
                    blocks[index].indent = 0
                }
                return .changed(EditorCaret(index: index, offset: 0))
            }
            let (first, second) = splitText(b.text, at: caret)
            blocks[index].text = first
            var kind = b.kind
            if case .todo = kind { kind = .todo(checked: false) }
            blocks.insert(Block(kind: kind, text: second, indent: b.indent), at: index + 1)
            return .changed(EditorCaret(index: index + 1, offset: 0))
        }
    }

    /// Splits inline Markdown at `offset`. When the split falls inside a styled span the span is closed
    /// in the first half and reopened in the second, so both halves stay well formed.
    public static func splitText(_ text: String, at offset: Int) -> (String, String) {
        let ns = text as NSString
        var caret = max(0, min(offset, ns.length))
        let spans = InlineMarkdown.spans(in: text)
        // Keep the caret out of marker characters: right after an opening marker the whole span goes
        // to the second half, right before a closing marker it stays in the first.
        var moved = true
        var rounds = 0
        while moved, rounds < 16 {
            moved = false
            rounds += 1
            for s in spans {
                if caret > s.open.location, caret <= NSMaxRange(s.open) {
                    caret = s.open.location
                    moved = true
                } else if caret >= s.close.location, caret < NSMaxRange(s.close) {
                    caret = NSMaxRange(s.close)
                    moved = true
                }
            }
        }
        let enclosing = spans.filter { caret > $0.content.location && caret < NSMaxRange($0.content) }
        var head = ns.substring(to: caret)
        var tail = ns.substring(from: caret)
        if enclosing.isEmpty { return (head, tail) }
        // Whitespace next to a marker would stop it from rendering ("** text**"): keep it outside.
        let trailing = String(head.reversed().prefix(while: { $0 == " " || $0 == "\t" }).reversed())
        head = String(head.dropLast(trailing.count))
        let leading = String(tail.prefix(while: { $0 == " " || $0 == "\t" }))
        tail = String(tail.dropFirst(leading.count))
        let first = head + enclosing.reversed().map { ns.substring(with: $0.close) }.joined() + trailing
        let second = leading + enclosing.map { ns.substring(with: $0.open) }.joined() + tail
        return (first, second)
    }

    // MARK: Backspace / Delete

    /// Backspace with the caret at the very start of block `index`. Returns the new caret, or nil
    /// when there is nothing to do.
    public static func backspaceAtStart(_ blocks: inout [Block], index: Int) -> EditorCaret? {
        guard blocks.indices.contains(index) else { return nil }
        let b = blocks[index]
        if b.kind.isListItem, b.indent > 0 {
            shiftSubtree(&blocks, from: index, by: -1)
            return EditorCaret(index: index, offset: 0)
        }
        switch b.kind {
        case .paragraph: break
        case .code, .image, .table:
            // Raw blocks: only an empty one goes away, the others keep their text.
            if b.text.isEmpty {
                blocks.remove(at: index)
                if blocks.isEmpty { blocks.append(Block()) }
                let target = max(0, index - 1)
                return EditorCaret(index: target, offset: (blocks[target].text as NSString).length)
            }
            return nil
        case .divider:
            blocks.remove(at: index)
            if blocks.isEmpty { blocks.append(Block()) }
            let target = max(0, index - 1)
            return EditorCaret(index: target, offset: (blocks[target].text as NSString).length)
        default:
            blocks[index].kind = .paragraph
            blocks[index].indent = 0
            return EditorCaret(index: index, offset: 0)
        }
        // Plain paragraph.
        guard index > 0 else { return nil }
        let prev = blocks[index - 1]
        switch prev.kind {
        case .divider:
            blocks.remove(at: index - 1)
            return EditorCaret(index: index - 1, offset: 0)
        case .code, .image, .table:
            if b.text.isEmpty {
                blocks.remove(at: index)
                return EditorCaret(index: index - 1, offset: (prev.text as NSString).length)
            }
            return EditorCaret(index: index - 1, offset: (prev.text as NSString).length)
        default:
            let junction = (prev.text as NSString).length
            blocks[index - 1].text = prev.text + b.text
            blocks.remove(at: index)
            return EditorCaret(index: index - 1, offset: junction)
        }
    }

    /// Forward-delete with the caret at the end of block `index`: pulls the next block up.
    public static func deleteAtEnd(_ blocks: inout [Block], index: Int) -> EditorCaret? {
        guard blocks.indices.contains(index), blocks.indices.contains(index + 1) else { return nil }
        let b = blocks[index]
        let next = blocks[index + 1]
        let end = (b.text as NSString).length
        switch next.kind {
        case .divider:
            blocks.remove(at: index + 1)
            return EditorCaret(index: index, offset: end)
        case .code, .image, .table:
            if next.text.isEmpty { blocks.remove(at: index + 1); return EditorCaret(index: index, offset: end) }
            return nil
        default:
            switch b.kind {
            case .code, .image, .table, .divider: return nil
            default: break
            }
            blocks[index].text = b.text + next.text
            blocks.remove(at: index + 1)
            return EditorCaret(index: index, offset: end)
        }
    }

    // MARK: Markdown shortcuts while typing

    /// Call after the text of block `index` changed with the caret at `caret`. Converts the block when
    /// the user just typed a Markdown trigger (`# `, `- `, `1. `, `[] `, `> `, ```` ``` ````, `---`).
    public static func applyShortcut(_ blocks: inout [Block], index: Int, caret: Int) -> EditorCaret? {
        guard blocks.indices.contains(index) else { return nil }
        let b = blocks[index]
        let text = b.text
        let ns = text as NSString

        switch b.kind {
        case .paragraph:
            if text == "---", caret == 3 {
                blocks[index] = Block(id: b.id, kind: .divider)
                if !blocks.indices.contains(index + 1) || blocks[index + 1].kind != .paragraph {
                    blocks.insert(Block(), at: index + 1)
                }
                return EditorCaret(index: index + 1, offset: 0)
            }
            if text == "```", caret == 3 {
                blocks[index] = Block(id: b.id, kind: .code(language: ""), text: "")
                return EditorCaret(index: index, offset: 0)
            }
            let triggers: [(String, BlockKind)] = [
                ("### ", .heading(3)), ("## ", .heading(2)), ("# ", .heading(1)),
                ("- [ ] ", .todo(checked: false)), ("- [x] ", .todo(checked: true)),
                ("[] ", .todo(checked: false)), ("[ ] ", .todo(checked: false)), ("[x] ", .todo(checked: true)),
                ("- ", .bullet), ("* ", .bullet), ("> ", .quote),
            ]
            for (prefix, kind) in triggers where text.hasPrefix(prefix) && caret == (prefix as NSString).length {
                blocks[index].kind = kind
                blocks[index].text = String(text.dropFirst(prefix.count))
                return EditorCaret(index: index, offset: 0)
            }
            // "12. " numbered
            let digits = text.prefix(while: { $0.isASCII && $0.isNumber })
            if !digits.isEmpty, digits.count <= 4, text.dropFirst(digits.count).hasPrefix(". "),
               caret == digits.count + 2 {
                blocks[index].kind = .numbered
                blocks[index].text = String(text.dropFirst(digits.count + 2))
                return EditorCaret(index: index, offset: 0)
            }
        case .bullet:
            for prefix in ["[] ", "[ ] "] where text.hasPrefix(prefix) && caret == (prefix as NSString).length {
                blocks[index].kind = .todo(checked: false)
                blocks[index].text = String(text.dropFirst(prefix.count))
                return EditorCaret(index: index, offset: 0)
            }
            if text.hasPrefix("[x] "), caret == 4 {
                blocks[index].kind = .todo(checked: true)
                blocks[index].text = String(text.dropFirst(4))
                return EditorCaret(index: index, offset: 0)
            }
        default:
            break
        }
        _ = ns
        return nil
    }

    // MARK: Convert (slash menu, "Turn into")

    public static func convert(_ blocks: inout [Block], index: Int, to kind: BlockKind, text newText: String? = nil) -> EditorCaret {
        guard blocks.indices.contains(index) else { return EditorCaret(index: 0, offset: 0) }
        var b = blocks[index]
        switch kind {
        case .divider:
            blocks[index] = Block(id: b.id, kind: .divider)
            if !blocks.indices.contains(index + 1) || blocks[index + 1].kind != .paragraph {
                blocks.insert(Block(), at: index + 1)
            }
            return EditorCaret(index: index + 1, offset: 0)
        case .image:
            b.kind = .image
            b.text = newText ?? (b.text.isEmpty ? "![image](https://)" : b.text)
            b.indent = 0
        case .table:
            b.kind = .table
            b.text = newText ?? (b.text.isEmpty ? "| Column 1 | Column 2 |\n| --- | --- |\n|  |  |" : b.text)
            b.indent = 0
        default:
            b.kind = kind
            if let t = newText { b.text = t }
            if !kind.isListItem { b.indent = 0 }
        }
        blocks[index] = Block(id: b.id, kind: b.kind, text: b.text, indent: b.indent)
        return EditorCaret(index: index, offset: (b.text as NSString).length)
    }

    // MARK: Indent / outdent

    @discardableResult
    public static func indent(_ blocks: inout [Block], index: Int) -> Bool {
        guard blocks.indices.contains(index), blocks[index].kind.isListItem, index > 0 else { return false }
        // Nearest previous list item (skipping empty paragraphs, which are not serialized).
        var p = index - 1
        while p >= 0, blocks[p].isEmptyParagraph { p -= 1 }
        guard p >= 0, blocks[p].kind.isListItem else { return false }
        guard blocks[index].indent <= blocks[p].indent, blocks[index].indent < Markdown.maxIndent else { return false }
        shiftSubtree(&blocks, from: index, by: 1)
        return true
    }

    @discardableResult
    public static func outdent(_ blocks: inout [Block], index: Int) -> Bool {
        guard blocks.indices.contains(index), blocks[index].kind.isListItem, blocks[index].indent > 0 else { return false }
        shiftSubtree(&blocks, from: index, by: -1)
        return true
    }

    /// Moves a list item and the deeper items directly below it.
    static func shiftSubtree(_ blocks: inout [Block], from index: Int, by delta: Int) {
        let base = blocks[index].indent
        var j = index
        while j < blocks.count {
            if j > index {
                guard blocks[j].kind.isListItem, blocks[j].indent > base else { break }
            }
            blocks[j].indent = max(0, min(Markdown.maxIndent, blocks[j].indent + delta))
            j += 1
        }
    }

    // MARK: Misc

    /// Keep an empty paragraph at the end so there is always somewhere to click and type.
    public static func ensureTrailingParagraph(_ blocks: inout [Block]) {
        if blocks.last?.kind != .paragraph { blocks.append(Block()) }
    }

    /// Index of the nearest block at or after/before `index` that can hold the caret.
    public static func nextTextBlock(_ blocks: [Block], after index: Int) -> Int? {
        var j = index + 1
        while j < blocks.count { if blocks[j].kind.hasText { return j }; j += 1 }
        return nil
    }

    public static func previousTextBlock(_ blocks: [Block], before index: Int) -> Int? {
        var j = index - 1
        while j >= 0 { if blocks[j].kind.hasText { return j }; j -= 1 }
        return nil
    }

    /// Replaces block `index` with the blocks parsed from `markdown` (AI "Insert below" / "Replace").
    @discardableResult
    public static func insertMarkdown(_ blocks: inout [Block], after index: Int, markdown: String, replacing: Bool = false) -> EditorCaret {
        var new = Markdown.parse(markdown)
        if new.isEmpty { new = [Block(kind: .paragraph, text: markdown)] }
        let at = replacing ? index : index + 1
        if replacing, blocks.indices.contains(index) { blocks.remove(at: index) }
        blocks.insert(contentsOf: new, at: min(at, blocks.count))
        ensureTrailingParagraph(&blocks)
        let last = min(at + new.count - 1, blocks.count - 1)
        return EditorCaret(index: last, offset: (blocks[last].text as NSString).length)
    }

    /// Toggle the checkbox of a to-do block.
    public static func toggleTodo(_ blocks: inout [Block], index: Int) {
        guard blocks.indices.contains(index), case let .todo(checked) = blocks[index].kind else { return }
        blocks[index].kind = .todo(checked: !checked)
    }
}

// MARK: - Slash menu

public struct SlashItem: Identifiable, Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case turnInto(BlockKind)
        case askAI
        case ai(TransformAction)
        case linkToPage
    }

    public var id: String
    public var title: String
    public var subtitle: String
    public var symbol: String
    public var keywords: [String]
    public var section: String
    public var action: Action
}

public enum SlashMenu {
    public static let all: [SlashItem] = {
        func item(_ id: String, _ title: String, _ sub: String, _ symbol: String, _ kw: [String], _ section: String, _ action: SlashItem.Action) -> SlashItem {
            SlashItem(id: id, title: title, subtitle: sub, symbol: symbol, keywords: kw, section: section, action: action)
        }
        return [
            item("text", "Text", "Plain paragraph", "textformat", ["paragraph", "p", "plain"], "Basic", .turnInto(.paragraph)),
            item("h1", "Heading 1", "Big section heading", "textformat.size.larger", ["h1", "title", "#"], "Basic", .turnInto(.heading(1))),
            item("h2", "Heading 2", "Medium section heading", "textformat.size", ["h2", "##"], "Basic", .turnInto(.heading(2))),
            item("h3", "Heading 3", "Small section heading", "textformat.size.smaller", ["h3", "###"], "Basic", .turnInto(.heading(3))),
            item("bullet", "Bulleted list", "A simple bulleted list", "list.bullet", ["ul", "unordered", "-"], "Basic", .turnInto(.bullet)),
            item("numbered", "Numbered list", "A list with numbering", "list.number", ["ol", "ordered", "1."], "Basic", .turnInto(.numbered)),
            item("todo", "To-do list", "Track tasks with checkboxes", "checkmark.square", ["todo", "task", "checkbox", "check", "[]"], "Basic", .turnInto(.todo(checked: false))),
            item("quote", "Quote", "Capture a quote", "text.quote", ["blockquote", ">"], "Basic", .turnInto(.quote)),
            item("note", "Callout: Note", "Highlight a note", "info.circle", ["callout", "info"], "Callouts", .turnInto(.callout(.note))),
            item("tip", "Callout: Tip", "Highlight a tip", "lightbulb", ["callout", "idea"], "Callouts", .turnInto(.callout(.tip))),
            item("important", "Callout: Important", "Highlight something important", "exclamationmark.bubble", ["callout"], "Callouts", .turnInto(.callout(.important))),
            item("warning", "Callout: Warning", "Warn about something", "exclamationmark.triangle", ["callout", "caution"], "Callouts", .turnInto(.callout(.warning))),
            item("caution", "Callout: Caution", "Flag a risk", "exclamationmark.octagon", ["callout", "danger"], "Callouts", .turnInto(.callout(.caution))),
            item("code", "Code", "A fenced code block", "chevron.left.forwardslash.chevron.right", ["snippet", "```", "pre"], "Advanced", .turnInto(.code(language: ""))),
            item("divider", "Divider", "Visually divide blocks", "minus", ["hr", "line", "---", "separator"], "Advanced", .turnInto(.divider)),
            item("image", "Image", "Link an image by URL", "photo", ["picture", "img"], "Advanced", .turnInto(.image)),
            item("table", "Table", "A simple table (raw Markdown)", "tablecells", ["grid", "|"], "Advanced", .turnInto(.table)),
            item("pagelink", "Link to page", "Insert a link to another page", "link", ["mention", "page", "@"], "Advanced", .linkToPage),
            item("askai", "Ask AI", "Ask a question about your notes", "sparkles", ["ai", "question", "chat", "assistant"], "AI", .askAI),
            item("ai-continue", "AI: Continue writing", "Let AI continue this page", "pencil.line", ["ai", "write"], "AI", .ai(.continue)),
            item("ai-summarize", "AI: Summarize page", "Summarize this page", "text.alignleft", ["ai", "tldr"], "AI", .ai(.summarize)),
            item("ai-actions", "AI: Find action items", "Pull out tasks from this page", "checklist", ["ai", "todo", "tasks"], "AI", .ai(.actionItems)),
            item("ai-improve", "AI: Improve writing", "Polish this page", "wand.and.stars", ["ai", "rewrite"], "AI", .ai(.improve)),
        ]
    }()

    public static func items(matching query: String) -> [SlashItem] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return all }
        func score(_ it: SlashItem) -> Int? {
            let t = it.title.lowercased()
            if t == q { return 0 }
            if t.hasPrefix(q) { return 1 }
            if t.split(separator: " ").contains(where: { $0.hasPrefix(q) }) { return 2 }
            if it.keywords.contains(where: { $0.hasPrefix(q) }) { return 3 }
            if t.contains(q) { return 4 }
            if it.keywords.contains(where: { $0.contains(q) }) { return 5 }
            return nil
        }
        return all.enumerated().compactMap { n, it in score(it).map { (it, $0, n) } }
            .sorted { ($0.1, $0.2) < ($1.1, $1.2) }.map(\.0)
    }
}
