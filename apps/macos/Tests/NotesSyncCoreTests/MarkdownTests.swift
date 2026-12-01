import XCTest
@testable import NotesSyncCore

func kinds(_ blocks: [Block]) -> [BlockKind] { blocks.map(\.kind) }
func shape(_ blocks: [Block]) -> [String] {
    blocks.map { b in
        let k: String
        switch b.kind {
        case .paragraph: k = "p"
        case .heading(let n): k = "h\(n)"
        case .bullet: k = "ul"
        case .numbered: k = "ol"
        case .todo(let c): k = c ? "done" : "todo"
        case .quote: k = "quote"
        case .callout(let c): k = "callout:\(c.rawValue)"
        case .code(let l): k = "code:\(l)"
        case .divider: k = "hr"
        case .image: k = "img"
        case .table: k = "table"
        }
        return "\(k)\(b.indent > 0 ? "@\(b.indent)" : "")|\(b.text)"
    }
}

final class MarkdownTests: XCTestCase {
    static let fixturesDir: URL = {
        // apps/macos/Tests/NotesSyncCoreTests/MarkdownTests.swift -> repo root is 5 levels up
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url.appendingPathComponent("docs/fixtures/markdown", isDirectory: true)
    }()

    func testFixturesRoundTripByteForByte() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.fixturesDir.path)
            .filter { $0.hasSuffix(".md") && $0 != "README.md" }.sorted()
        XCTAssertGreaterThanOrEqual(files.count, 4, "fixtures not found at \(Self.fixturesDir.path)")
        for name in files {
            let data = try Data(contentsOf: Self.fixturesDir.appendingPathComponent(name))
            let source = String(decoding: data, as: UTF8.self)
            let out = Markdown.serialize(Markdown.parse(source))
            XCTAssertEqual(out, source, "fixture \(name) did not round-trip")
        }
    }

    func testEmptyContent() {
        XCTAssertEqual(Markdown.parse(""), [])
        XCTAssertEqual(Markdown.serialize([]), "")
        XCTAssertEqual(Markdown.serialize([Block()]), "", "an empty paragraph is not written")
    }

    func testParsesBlocksOfFixtureOne() throws {
        let data = try Data(contentsOf: Self.fixturesDir.appendingPathComponent("01-blocks.md"))
        let blocks = Markdown.parse(String(decoding: data, as: UTF8.self))
        let s = shape(blocks)
        XCTAssertEqual(s[0], "h1|Heading one")
        XCTAssertTrue(s[1].hasPrefix("p|Some paragraph with **bold**"))
        XCTAssertTrue(s[1].contains("\nA soft line break"), "soft breaks stay in one paragraph")
        XCTAssertEqual(Array(s[2...4]), ["h2|Heading two", "h3|Heading three", "ul|Bullet one"])
        XCTAssertTrue(s.contains("ul@2|Deeper bullet"))
        XCTAssertTrue(s.contains("ol@1|Nested second"))
        XCTAssertTrue(s.contains("done|Done task"))
        XCTAssertTrue(s.contains("todo@1|Nested task"))
        XCTAssertTrue(s.contains("quote|A quote\non two lines"))
        XCTAssertTrue(s.contains("callout:TIP|Callouts use GitHub alert syntax."))
        XCTAssertTrue(s.contains(where: { $0.hasPrefix("code:python|def hello():") }))
        XCTAssertTrue(s.contains("hr|"))
        XCTAssertTrue(s.contains("img|![Diagram](https://example.com/diagram.png)"))
    }

    func testCodeIsNeverParsed() {
        let src = "```\n# not a heading\n- [ ] not a todo\n\n> not a quote\n```\n"
        let blocks = Markdown.parse(src)
        XCTAssertEqual(shape(blocks), ["code:|# not a heading\n- [ ] not a todo\n\n> not a quote"])
        XCTAssertEqual(Markdown.serialize(blocks), src)
    }

    func testCodeWithFenceInside() {
        let blocks = [Block(kind: .code(language: "md"), text: "```swift\nlet a = 1\n```")]
        let out = Markdown.serialize(blocks)
        XCTAssertEqual(out, "````md\n```swift\nlet a = 1\n```\n````\n")
        XCTAssertEqual(shape(Markdown.parse(out)), shape(blocks))
    }

    func testUnsupportedSyntaxStaysParagraph() {
        for src in ["* star bullet\n", "+ plus\n", "1) paren\n", "#### four\n", "<div>x</div>\n", "Setext\n=====\n", "***\n"] {
            let blocks = Markdown.parse(src)
            XCTAssertEqual(blocks.count, 1, src)
            XCTAssertEqual(blocks[0].kind, .paragraph, src)
            XCTAssertEqual(Markdown.serialize(blocks), src, "round trip \(src)")
        }
    }

    func testCanonicalizesSpacing() {
        let messy = "# T\n\n\n\nPara   \n\n\n- a  \n- b\n\n\n\n"
        XCTAssertEqual(Markdown.serialize(Markdown.parse(messy)), "# T\n\nPara\n\n- a\n- b\n")
    }

    func testNumberedItemsAreRenumbered() {
        let src = "3. c\n7. d\n   9. nested\n   2. nested two\n1. e\n"
        XCTAssertEqual(Markdown.serialize(Markdown.parse(src)), "1. c\n2. d\n   1. nested\n   2. nested two\n3. e\n")
    }

    func testNumberRunsRestartAfterOtherSiblings() {
        let blocks = [
            Block(kind: .numbered, text: "a"), Block(kind: .numbered, text: "b"),
            Block(kind: .bullet, text: "x"),
            Block(kind: .numbered, text: "c"),
        ]
        XCTAssertEqual(Markdown.serialize(blocks), "1. a\n2. b\n- x\n1. c\n")
        XCTAssertEqual(Markdown.numberLabels(blocks), [1, 2, nil, 1])
    }

    func testNestedIndentUsesParentWidth() {
        let blocks = [
            Block(kind: .numbered, text: "one"),
            Block(kind: .bullet, text: "under numbered", indent: 1),
            Block(kind: .todo(checked: false), text: "deeper", indent: 2),
            Block(kind: .bullet, text: "top"),
            Block(kind: .numbered, text: "numbered under bullet", indent: 1),
            Block(kind: .numbered, text: "second", indent: 1),
        ]
        let out = Markdown.serialize(blocks)
        XCTAssertEqual(out, """
            1. one
               - under numbered
                 - [ ] deeper
            - top
              1. numbered under bullet
              2. second

            """)
        XCTAssertTrue(zip(shape(Markdown.parse(out)), shape(blocks)).allSatisfy { $0 == $1 }, "parse(serialize) is stable")
    }

    func testLenientNestedIndentation() {
        let src = "- a\n    - b\n        - c\n- d\n1. x\n  1. y\n"
        let s = shape(Markdown.parse(src))
        XCTAssertEqual(s, ["ul|a", "ul@1|b", "ul@2|c", "ul|d", "ol|x", "ol@1|y"])
    }

    func testListSpacingIsPreserved() {
        let tight = "- a\n1. b\n"
        let loose = "- a\n\n1. b\n"
        XCTAssertEqual(Markdown.serialize(Markdown.parse(tight)), tight)
        XCTAssertEqual(Markdown.serialize(Markdown.parse(loose)), loose)
        // Blocks created by the editor default to the canonical single newline.
        XCTAssertEqual(Markdown.serialize([Block(kind: .bullet, text: "a"), Block(kind: .numbered, text: "b")]), tight)
    }

    func testBlankLineStartsANewNumberedRun() {
        let src = "1. a\n2. b\n\n3. c\n4. d\n"
        let blocks = Markdown.parse(src)
        XCTAssertEqual(blocks.map(\.blankLineBefore), [false, false, true, false])
        XCTAssertEqual(Markdown.numberLabels(blocks), [1, 2, 1, 2])
        XCTAssertEqual(Markdown.serialize(blocks), "1. a\n2. b\n\n1. c\n2. d\n")
        // Blocks made by the editor have no blank line before them.
        XCTAssertFalse(Block(kind: .numbered, text: "x").blankLineBefore)
        var edited = blocks
        edited[2].blankLineBefore = false
        XCTAssertEqual(Markdown.serialize(edited), "1. a\n2. b\n3. c\n4. d\n")
    }

    func testChildIndentationFollowsTheParentMarkerWidth() {
        var blocks: [Block] = []
        for i in 1...11 { blocks.append(Block(kind: .numbered, text: "item \(i)")) }
        blocks.insert(Block(kind: .bullet, text: "under ten", indent: 1), at: 10)  // after item 10
        let out = Markdown.serialize(blocks)
        XCTAssertTrue(out.contains("10. item 10\n    - under ten\n11. item 11"), out)
        let parsed = Markdown.parse(out)
        XCTAssertEqual(parsed[10].indent, 1)
        XCTAssertEqual(parsed[10].kind, .bullet)
        XCTAssertEqual(Markdown.serialize(parsed), out)
        // 9. keeps 3 spaces
        let nine = (1...9).map { "\($0). n\($0)" }.joined(separator: "\n") + "\n   - child\n"
        XCTAssertEqual(Markdown.serialize(Markdown.parse(nine)), nine)
    }

    func testListItemContinuationLines() {
        let src = "- first line\n  second line\n- next\n"
        let blocks = Markdown.parse(src)
        XCTAssertEqual(shape(blocks), ["ul|first line\nsecond line", "ul|next"])
        XCTAssertEqual(Markdown.serialize(blocks), src)
    }

    func testListInterruptsParagraph() {
        let blocks = Markdown.parse("Intro:\n- a\n- b\n")
        XCTAssertEqual(shape(blocks), ["p|Intro:", "ul|a", "ul|b"])
        // A line like "2020. A year" is not a list when it only continues a paragraph.
        XCTAssertEqual(shape(Markdown.parse("Born in\n2020. Great year\n")), ["p|Born in\n2020. Great year"])
    }

    func testEmptyItemsRoundTrip() {
        let src = "-\n- [ ]\n1.\n\n#\n\n>\n"
        let blocks = Markdown.parse(src)
        XCTAssertEqual(shape(blocks), ["ul|", "todo|", "ol|", "h1|", "quote|"])
        XCTAssertEqual(Markdown.serialize(blocks), "-\n- [ ]\n1.\n\n#\n\n>\n")
    }

    func testCalloutsAndQuotes() {
        let src = "> [!NOTE]\n> a\n>\n> b\n\n> plain\n>\n> quote\n"
        let blocks = Markdown.parse(src)
        XCTAssertEqual(shape(blocks), ["callout:NOTE|a\n\nb", "quote|plain\n\nquote"])
        XCTAssertEqual(Markdown.serialize(blocks), src)
        for k in CalloutKind.allCases {
            XCTAssertEqual(shape(Markdown.parse("> [!\(k.rawValue)]\n> x\n")), ["callout:\(k.rawValue)|x"])
        }
    }

    func testCalloutWithBlankBodyIsStable() {
        // Found by the fuzz test: a whitespace-only body line must not flip-flop between runs.
        let once = Markdown.serialize(Markdown.parse("> [!TIP]\n>   \n"))
        XCTAssertEqual(once, "> [!TIP]\n")
        XCTAssertEqual(Markdown.serialize(Markdown.parse(once)), once)
    }

    func testTabIndentedContinuationLinesAreStable() {
        // Found by the fuzz test: tabs count as 4 columns but are one character.
        for src in ["10.   1. text\n\t> ", "- [x] a\n\t# "] {
            let once = Markdown.serialize(Markdown.parse(src))
            XCTAssertEqual(Markdown.serialize(Markdown.parse(once)), once, src.debugDescription)
        }
    }

    func testCRLFIsNormalised() {
        XCTAssertEqual(Markdown.serialize(Markdown.parse("# T\r\n\r\ntext\r\n")), "# T\n\ntext\n")
    }

    func testTableIsKeptRaw() {
        let src = "| a | b |\n| - | - |\n| 1 | 2 |\n"
        let blocks = Markdown.parse(src)
        XCTAssertEqual(kinds(blocks), [.table])
        XCTAssertEqual(Markdown.serialize(blocks), src)
    }

    func testPageLinkInParagraphKeepsText() {
        let src = "See [Note](page://4f0c2a8e-8a39-4a8e-9a7e-0f6d1c2b3a4d) and **bold** here.\n"
        XCTAssertEqual(Markdown.serialize(Markdown.parse(src)), src)
    }

    func testUnicodeAndEmojiRoundTrip() {
        let src = "# 🚀 Héllo 世界\n\n- 日本語 **太字**\n\nمرحبا\n"
        XCTAssertEqual(Markdown.serialize(Markdown.parse(src)), src)
    }

    func testFuzzParseSerializeIsIdempotent() {
        // serialize(parse(x)) must be a fixed point for any input.
        var rng = SystemRandomNumberGenerator()
        let pieces = ["# ", "## ", "- ", "- [ ] ", "- [x] ", "1. ", "> ", "```", "---", "  ", "   ", "text", "**b**", "\n", "\n\n", "|", "![a](u)", "> [!TIP]", ">", "10. ", "\t", "x"]
        let rounds = Int(ProcessInfo.processInfo.environment["NOTESSYNC_FUZZ"] ?? "") ?? 400
        for _ in 0..<rounds {
            var s = ""
            for _ in 0..<Int.random(in: 1...14, using: &rng) { s += pieces.randomElement(using: &rng)! }
            let once = Markdown.serialize(Markdown.parse(s))
            let twice = Markdown.serialize(Markdown.parse(once))
            XCTAssertEqual(once, twice, "not a fixed point for input \(s.debugDescription)")
        }
    }
}
