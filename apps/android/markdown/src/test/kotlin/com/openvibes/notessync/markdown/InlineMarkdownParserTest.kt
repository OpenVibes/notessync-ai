package com.openvibes.notessync.markdown

import org.junit.Assert.assertEquals
import org.junit.Test

class InlineMarkdownParserTest {

    @Test
    fun parsesAllSupportedInlineFormats() {
        val input = "With **bold**, *italic*, `code`, ~~strike~~, [ext](https://example.com) and [Note](page://abc-123)."
        val nodes = InlineMarkdownParser.parse(input)

        val expected = listOf(
            InlineNode.Text("With "),
            InlineNode.Bold(listOf(InlineNode.Text("bold"))),
            InlineNode.Text(", "),
            InlineNode.Italic(listOf(InlineNode.Text("italic"))),
            InlineNode.Text(", "),
            InlineNode.Code("code"),
            InlineNode.Text(", "),
            InlineNode.Strike(listOf(InlineNode.Text("strike"))),
            InlineNode.Text(", "),
            InlineNode.Link(text = "ext", url = "https://example.com", isPageLink = false),
            InlineNode.Text(" and "),
            InlineNode.Link(text = "Note", url = "page://abc-123", isPageLink = true),
            InlineNode.Text("."),
        )
        assertEquals(expected, nodes)
    }

    @Test
    fun inlineCodePreservesFormattingCharactersLiterally() {
        val input = "Use `**not bold**` and `*not italic*`"
        val nodes = InlineMarkdownParser.parse(input)

        val expected = listOf(
            InlineNode.Text("Use "),
            InlineNode.Code("**not bold**"),
            InlineNode.Text(" and "),
            InlineNode.Code("*not italic*"),
        )
        assertEquals(expected, nodes)
    }

    @Test
    fun unclosedMarkersRemainPlainText() {
        val input = "Math 2 * 3 and **unclosed"
        val nodes = InlineMarkdownParser.parse(input)
        assertEquals(listOf(InlineNode.Text("Math 2 * 3 and **unclosed")), nodes)
    }
}
