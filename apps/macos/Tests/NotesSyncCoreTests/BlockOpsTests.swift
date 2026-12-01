import XCTest
@testable import NotesSyncCore

final class BlockOpsTests: XCTestCase {
    private func blocks(_ md: String) -> [Block] { Markdown.parse(md) }

    // MARK: split (Return)

    func testSplitParagraph() {
        var b = [Block(text: "hello world")]
        let out = BlockOps.returnKey(&b, index: 0, selection: NSRange(location: 5, length: 0))
        XCTAssertEqual(out, .changed(EditorCaret(index: 1, offset: 0)))
        XCTAssertEqual(shape(b), ["p|hello", "p| world"])
    }

    func testSplitWithSelectionDeletesIt() {
        var b = [Block(text: "hello brave world")]
        _ = BlockOps.returnKey(&b, index: 0, selection: NSRange(location: 5, length: 6))
        XCTAssertEqual(shape(b), ["p|hello", "p| world"])
    }

    func testReturnContinuesLists() {
        var b = blocks("- one\n- [x] two\n  - three\n")
        _ = BlockOps.returnKey(&b, index: 1, selection: NSRange(location: 3, length: 0))
        XCTAssertEqual(shape(b), ["ul|one", "done|two", "todo|", "ul@1|three"])
        var n = blocks("1. a\n")
        _ = BlockOps.returnKey(&n, index: 0, selection: NSRange(location: 1, length: 0))
        XCTAssertEqual(shape(n), ["ol|a", "ol|"])
        XCTAssertEqual(Markdown.numberLabels(n), [1, 2])
    }

    func testReturnOnEmptyItemEndsTheList() {
        var b = blocks("- a\n-\n")
        let out = BlockOps.returnKey(&b, index: 1, selection: NSRange(location: 0, length: 0))
        XCTAssertEqual(out, .changed(EditorCaret(index: 1, offset: 0)))
        XCTAssertEqual(shape(b), ["ul|a", "p|"])
    }

    func testReturnOnEmptyNestedItemOutdents() {
        var b = blocks("- a\n  -\n")
        _ = BlockOps.returnKey(&b, index: 1, selection: NSRange(location: 0, length: 0))
        XCTAssertEqual(shape(b), ["ul|a", "ul|"])
    }

    func testReturnInHeadingMakesParagraph() {
        var b = blocks("# Title\n")
        _ = BlockOps.returnKey(&b, index: 0, selection: NSRange(location: 5, length: 0))
        XCTAssertEqual(shape(b), ["h1|Title", "p|"])
    }

    func testReturnInCodeAndQuote() {
        var code = [Block(kind: .code(language: ""), text: "a")]
        XCTAssertEqual(BlockOps.returnKey(&code, index: 0, selection: NSRange(location: 1, length: 0)), .insertNewline)
        var quote = [Block(kind: .quote, text: "a")]
        XCTAssertEqual(BlockOps.returnKey(&quote, index: 0, selection: NSRange(location: 1, length: 0)), .insertNewline)
        quote[0].text = "a\n"
        let out = BlockOps.returnKey(&quote, index: 0, selection: NSRange(location: 2, length: 0))
        XCTAssertEqual(out, .changed(EditorCaret(index: 1, offset: 0)))
        XCTAssertEqual(shape(quote), ["quote|a", "p|"])
    }

    func testTripleBacktickParagraphBecomesCodeOnReturn() {
        var b = [Block(text: "```python")]
        _ = BlockOps.returnKey(&b, index: 0, selection: NSRange(location: 9, length: 0))
        XCTAssertEqual(kinds(b), [.code(language: "python")])
    }

    func testSplitInsideStyledSpanKeepsBothHalvesWellFormed() {
        XCTAssertEqual(BlockOps.splitText("a **bold text** b", at: 8).0, "a **bold**")
        XCTAssertEqual(BlockOps.splitText("a **bold text** b", at: 8).1, " **text** b")
        XCTAssertEqual(BlockOps.splitText("**ab**", at: 2).0, "")   // caret inside the opening marker: whole span moves down
        XCTAssertEqual(BlockOps.splitText("**ab**", at: 2).1, "**ab**")
        XCTAssertEqual(BlockOps.splitText("**ab**", at: 4).0, "**ab**")
        XCTAssertEqual(BlockOps.splitText("**ab**", at: 4).1, "")
        XCTAssertEqual(BlockOps.splitText("x [link](u)", at: 6).0, "x [lin](u)")
        XCTAssertEqual(BlockOps.splitText("x [link](u)", at: 6).1, "[k](u)")
        // nested: caret inside the italic inside the bold
        let (f, s) = BlockOps.splitText("**a *bc* d**", at: 6)
        XCTAssertEqual(f, "**a *b***")
        XCTAssertEqual(s, "***c* d**")
    }

    // MARK: backspace / merge

    func testBackspaceMergesIntoPrevious() {
        var b = [Block(text: "foo"), Block(text: "bar")]
        let c = BlockOps.backspaceAtStart(&b, index: 1)
        XCTAssertEqual(c, EditorCaret(index: 0, offset: 3))
        XCTAssertEqual(shape(b), ["p|foobar"])
    }

    func testBackspaceDeletesEmptyBlock() {
        var b = [Block(text: "foo"), Block(text: "")]
        XCTAssertEqual(BlockOps.backspaceAtStart(&b, index: 1), EditorCaret(index: 0, offset: 3))
        XCTAssertEqual(shape(b), ["p|foo"])
    }

    func testBackspaceTurnsFormattedBlockIntoParagraph() {
        var b = blocks("## Head\n\n- item\n\n> q\n")
        XCTAssertEqual(BlockOps.backspaceAtStart(&b, index: 0), EditorCaret(index: 0, offset: 0))
        XCTAssertEqual(b[0].kind, .paragraph)
        XCTAssertEqual(BlockOps.backspaceAtStart(&b, index: 1), EditorCaret(index: 1, offset: 0))
        XCTAssertEqual(b[1].kind, .paragraph)
        XCTAssertEqual(b[1].text, "item")
    }

    func testBackspaceOutdentsNestedItem() {
        var b = blocks("- a\n  - b\n")
        _ = BlockOps.backspaceAtStart(&b, index: 1)
        XCTAssertEqual(shape(b), ["ul|a", "ul|b"])
    }

    func testBackspaceRemovesDividerAbove() {
        var b = [Block(text: "a"), Block(kind: .divider), Block(text: "b")]
        XCTAssertEqual(BlockOps.backspaceAtStart(&b, index: 2), EditorCaret(index: 1, offset: 0))
        XCTAssertEqual(shape(b), ["p|a", "p|b"])
    }

    func testBackspaceAtDocumentStartDoesNothing() {
        var b = [Block(text: "a")]
        XCTAssertNil(BlockOps.backspaceAtStart(&b, index: 0))
    }

    func testDeleteAtEndPullsNextUp() {
        var b = [Block(text: "ab"), Block(text: "cd")]
        XCTAssertEqual(BlockOps.deleteAtEnd(&b, index: 0), EditorCaret(index: 0, offset: 2))
        XCTAssertEqual(shape(b), ["p|abcd"])
    }

    // MARK: shortcuts

    func testMarkdownShortcuts() {
        func run(_ typed: String) -> [Block] {
            var b = [Block(text: typed)]
            _ = BlockOps.applyShortcut(&b, index: 0, caret: (typed as NSString).length)
            return b
        }
        XCTAssertEqual(shape(run("# ")), ["h1|"])
        XCTAssertEqual(shape(run("## ")), ["h2|"])
        XCTAssertEqual(shape(run("### ")), ["h3|"])
        XCTAssertEqual(shape(run("- ")), ["ul|"])
        XCTAssertEqual(shape(run("* ")), ["ul|"])
        XCTAssertEqual(shape(run("1. ")), ["ol|"])
        XCTAssertEqual(shape(run("12. ")), ["ol|"])
        XCTAssertEqual(shape(run("[] ")), ["todo|"])
        XCTAssertEqual(shape(run("> ")), ["quote|"])
        XCTAssertEqual(shape(run("```")), ["code:|"])
        XCTAssertEqual(shape(run("---")), ["hr|", "p|"])
        XCTAssertEqual(shape(run("#hash")), ["p|#hash"], "no space, no shortcut")
        XCTAssertEqual(shape(run("text - ")), ["p|text - "])
    }

    func testShortcutOnlyFiresWhenTypedAtThePrefix() {
        var b = [Block(text: "- already text")]
        XCTAssertNil(BlockOps.applyShortcut(&b, index: 0, caret: 14))
        var bullet = [Block(kind: .bullet, text: "[] ")]
        _ = BlockOps.applyShortcut(&bullet, index: 0, caret: 3)
        XCTAssertEqual(shape(bullet), ["todo|"])
    }

    // MARK: convert

    func testConvertKeepsTextAndIndent() {
        var b = blocks("- a\n  - b\n")
        _ = BlockOps.convert(&b, index: 1, to: .numbered)
        XCTAssertEqual(shape(b), ["ul|a", "ol@1|b"])
        _ = BlockOps.convert(&b, index: 1, to: .heading(2))
        XCTAssertEqual(shape(b), ["ul|a", "h2|b"])
    }

    func testConvertToDividerAddsParagraph() {
        var b = [Block(text: "")]
        let c = BlockOps.convert(&b, index: 0, to: .divider)
        XCTAssertEqual(shape(b), ["hr|", "p|"])
        XCTAssertEqual(c, EditorCaret(index: 1, offset: 0))
    }

    // MARK: indent

    func testIndentAndOutdentMoveTheSubtree() {
        var b = blocks("- a\n- b\n  - c\n- d\n")
        XCTAssertTrue(BlockOps.indent(&b, index: 1))
        XCTAssertEqual(shape(b), ["ul|a", "ul@1|b", "ul@2|c", "ul|d"])
        XCTAssertFalse(BlockOps.indent(&b, index: 1), "cannot nest deeper than previous + 1")
        XCTAssertFalse(BlockOps.indent(&b, index: 0))
        XCTAssertTrue(BlockOps.outdent(&b, index: 1))
        XCTAssertEqual(shape(b), ["ul|a", "ul|b", "ul@1|c", "ul|d"])
        XCTAssertFalse(BlockOps.outdent(&b, index: 1))
    }

    func testIndentRenumbers() {
        var b = blocks("1. a\n2. b\n3. c\n")
        XCTAssertTrue(BlockOps.indent(&b, index: 1))
        XCTAssertEqual(Markdown.numberLabels(b), [1, 1, 2])
        XCTAssertEqual(Markdown.serialize(b), "1. a\n   1. b\n2. c\n")
    }

    func testToggleTodoAndTrailingParagraph() {
        var b = [Block(kind: .todo(checked: false), text: "t")]
        BlockOps.toggleTodo(&b, index: 0)
        XCTAssertEqual(b[0].kind, .todo(checked: true))
        BlockOps.ensureTrailingParagraph(&b)
        XCTAssertEqual(b.count, 2)
        BlockOps.ensureTrailingParagraph(&b)
        XCTAssertEqual(b.count, 2)
        XCTAssertEqual(Markdown.serialize(b), "- [x] t\n")
    }

    func testInsertMarkdownBelowAndReplace() {
        var b = [Block(text: "a"), Block(text: "b")]
        BlockOps.insertMarkdown(&b, after: 0, markdown: "- x\n- y\n")
        XCTAssertEqual(shape(b), ["p|a", "ul|x", "ul|y", "p|b"])
        BlockOps.insertMarkdown(&b, after: 3, markdown: "z", replacing: true)
        XCTAssertEqual(shape(b), ["p|a", "ul|x", "ul|y", "p|z"])
    }

    func testSlashMenuFiltering() {
        XCTAssertEqual(SlashMenu.items(matching: "").count, SlashMenu.all.count)
        XCTAssertEqual(SlashMenu.items(matching: "head").prefix(3).map(\.id), ["h1", "h2", "h3"])
        XCTAssertEqual(SlashMenu.items(matching: "todo").first?.id, "todo")
        XCTAssertEqual(SlashMenu.items(matching: "ask").first?.id, "askai")
        XCTAssertTrue(SlashMenu.items(matching: "zzzz").isEmpty)
        XCTAssertTrue(SlashMenu.all.contains { $0.action == .askAI })
    }
}
