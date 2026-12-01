import XCTest
@testable import NotesSyncCore

final class InlineTests: XCTestCase {
    private func describe(_ text: String) -> [String] {
        let ns = text as NSString
        return InlineMarkdown.spans(in: text).map { s in
            let k: String
            switch s.kind {
            case .bold: k = "b"
            case .italic: k = "i"
            case .strike: k = "s"
            case .code: k = "c"
            case .link(let u): k = "a(\(u))"
            }
            return "\(k):\(ns.substring(with: s.content))"
        }
    }

    func testBasicSpans() {
        XCTAssertEqual(describe("a **bold** and *it* and `code` and ~~gone~~"), ["b:bold", "i:it", "c:code", "s:gone"])
        XCTAssertEqual(describe("[text](https://x.y/z) tail"), ["a(https://x.y/z):text"])
    }

    func testNesting() {
        XCTAssertEqual(describe("**bold *and italic* here**"), ["b:bold *and italic* here", "i:and italic"])
        XCTAssertEqual(describe("***both***"), ["i:**both**", "b:both"])
        XCTAssertEqual(describe("[**bold link**](u)"), ["a(u):**bold link**", "b:bold link"])
    }

    func testNotSpans() {
        XCTAssertEqual(describe("2 * 3 * 4"), [])
        XCTAssertEqual(describe("**unclosed"), [])
        XCTAssertEqual(describe("a \\*not italic\\*"), [])
        XCTAssertEqual(describe("[no url]() and [also not]"), [])
        XCTAssertEqual(describe("snake_case_name"), [])
        XCTAssertEqual(describe("`**code stays literal**`"), ["c:**code stays literal**"])
    }

    func testPageLink() {
        let id = "4f0c2a8e-8a39-4a8e-9a7e-0f6d1c2b3a4d"
        let spans = InlineMarkdown.spans(in: "Go to [Notes](page://\(id)).")
        XCTAssertEqual(spans.count, 1)
        XCTAssertTrue(spans[0].isPageLink)
        if case .link(let url) = spans[0].kind { XCTAssertEqual(InlineMarkdown.pageID(fromURL: url), id) }
        XCTAssertEqual(InlineMarkdown.pageLink(title: "My [x]", id: id), "[My (x)](page://\(id))")
    }

    func testUTF16Ranges() {
        let text = "🚀 **go** ok"
        let s = InlineMarkdown.spans(in: text)[0]
        XCTAssertEqual((text as NSString).substring(with: s.range), "**go**")
        XCTAssertEqual((text as NSString).substring(with: s.open), "**")
    }

    // MARK: toggle

    func testWrapSelection() {
        let r = InlineFormat.toggle(.bold, in: "hello world", selection: NSRange(location: 6, length: 5))
        XCTAssertEqual(r.text, "hello **world**")
        XCTAssertEqual(r.selection, NSRange(location: 8, length: 5))
    }

    func testUnwrapSelection() {
        let r = InlineFormat.toggle(.bold, in: "hello **world**", selection: NSRange(location: 8, length: 5))
        XCTAssertEqual(r.text, "hello world")
        XCTAssertEqual(r.selection, NSRange(location: 6, length: 5))
        // selecting the markers too
        let r2 = InlineFormat.toggle(.bold, in: "hello **world**", selection: NSRange(location: 6, length: 9))
        XCTAssertEqual(r2.text, "hello world")
    }

    func testItalicInsideBoldIsNotConfused() {
        let r = InlineFormat.toggle(.italic, in: "**bold**", selection: NSRange(location: 2, length: 4))
        XCTAssertEqual(r.text, "***bold***")
        let back = InlineFormat.toggle(.italic, in: r.text, selection: r.selection)
        XCTAssertEqual(back.text, "**bold**")
    }

    func testCodeStrikeAndCaretCases() {
        XCTAssertEqual(InlineFormat.toggle(.code, in: "x", selection: NSRange(location: 0, length: 1)).text, "`x`")
        XCTAssertEqual(InlineFormat.toggle(.strike, in: "x", selection: NSRange(location: 0, length: 1)).text, "~~x~~")
        let empty = InlineFormat.toggle(.bold, in: "ab", selection: NSRange(location: 1, length: 0))
        XCTAssertEqual(empty.text, "a****b")
        XCTAssertEqual(empty.selection, NSRange(location: 3, length: 0))
        let inside = InlineFormat.toggle(.bold, in: "a **bc** d", selection: NSRange(location: 5, length: 0))
        XCTAssertEqual(inside.text, "a bc d")
    }

    func testWhitespaceStaysOutsideMarkers() {
        let r = InlineFormat.toggle(.bold, in: "a  word  b", selection: NSRange(location: 1, length: 8))
        XCTAssertEqual(r.text, "a  **word**  b")
    }

    func testLink() {
        let r = InlineFormat.toggle(.link, in: "see docs", selection: NSRange(location: 4, length: 4), linkURL: "https://a.b")
        XCTAssertEqual(r.text, "see [docs](https://a.b)")
        let empty = InlineFormat.toggle(.link, in: "see docs", selection: NSRange(location: 4, length: 4))
        XCTAssertEqual(empty.text, "see [docs]()")
        XCTAssertEqual(empty.selection, NSRange(location: 11, length: 0))
        let off = InlineFormat.toggle(.link, in: "see [docs](https://a.b)", selection: NSRange(location: 6, length: 4))
        XCTAssertEqual(off.text, "see docs")
    }
}
