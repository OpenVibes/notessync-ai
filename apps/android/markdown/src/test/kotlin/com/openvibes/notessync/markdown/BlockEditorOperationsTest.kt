package com.openvibes.notessync.markdown

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class BlockEditorOperationsTest {

    @Test
    fun splitParagraphCreatesNextParagraphAtCursor() {
        val p = MarkdownBlock.Paragraph(id = "p1", text = "Hello world")
        val result = BlockEditorOperations.splitBlock(listOf(p), "p1", cursorOffset = 5)

        assertEquals(2, result.blocks.size)
        assertEquals("Hello", (result.blocks[0] as MarkdownBlock.Paragraph).text)
        assertEquals(" world", (result.blocks[1] as MarkdownBlock.Paragraph).text)
        assertEquals(result.blocks[1].id, result.focusedBlockId)
        assertEquals(0, result.cursorOffset)
    }

    @Test
    fun splitListItemContinuesListAndEmptyItemEndsList() {
        val todo = MarkdownBlock.TodoItem(id = "t1", checked = true, text = "Ship v1")
        val afterSplit = BlockEditorOperations.splitBlock(listOf(todo), "t1", cursorOffset = 7)
        assertEquals(2, afterSplit.blocks.size)
        val second = afterSplit.blocks[1] as MarkdownBlock.TodoItem
        assertEquals(false, second.checked)
        assertEquals("", second.text)

        val afterEmptyEnter = BlockEditorOperations.splitBlock(afterSplit.blocks, second.id, cursorOffset = 0)
        assertEquals(2, afterEmptyEnter.blocks.size)
        assertTrue(afterEmptyEnter.blocks[1] is MarkdownBlock.Paragraph)
    }

    @Test
    fun backspaceAtStartMergesWithPreviousAndUnwrapsStyledBlocks() {
        val h1 = MarkdownBlock.Heading(id = "h1", level = 1, text = "Title")
        val unwrapped = BlockEditorOperations.mergeWithPrevious(listOf(h1), "h1")
        assertTrue(unwrapped.blocks[0] is MarkdownBlock.Paragraph)
        assertEquals("Title", (unwrapped.blocks[0] as MarkdownBlock.Paragraph).text)

        val p1 = MarkdownBlock.Paragraph(id = "p1", text = "Hello ")
        val p2 = MarkdownBlock.Paragraph(id = "p2", text = "world")
        val merged = BlockEditorOperations.mergeWithPrevious(listOf(p1, p2), "p2")
        assertEquals(1, merged.blocks.size)
        assertEquals("Hello world", (merged.blocks[0] as MarkdownBlock.Paragraph).text)
        assertEquals("p1", merged.focusedBlockId)
        assertEquals(6, merged.cursorOffset)
    }

    @Test
    fun markdownShortcutsConvertParagraphToTargetBlocks() {
        val shortcuts = listOf(
            "# Hello" to { b: MarkdownBlock -> b is MarkdownBlock.Heading && b.level == 1 && b.text == "Hello" },
            "## Sub" to { b: MarkdownBlock -> b is MarkdownBlock.Heading && b.level == 2 && b.text == "Sub" },
            "### Small" to { b: MarkdownBlock -> b is MarkdownBlock.Heading && b.level == 3 && b.text == "Small" },
            "- Item" to { b: MarkdownBlock -> b is MarkdownBlock.BulletItem && b.text == "Item" },
            "1. First" to { b: MarkdownBlock -> b is MarkdownBlock.NumberedItem && b.text == "First" },
            "[] Task" to { b: MarkdownBlock -> b is MarkdownBlock.TodoItem && !b.checked && b.text == "Task" },
            "> Quote" to { b: MarkdownBlock -> b is MarkdownBlock.Quote && b.text == "Quote" },
            "```" to { b: MarkdownBlock -> b is MarkdownBlock.Code },
        )

        for ((input, predicate) in shortcuts) {
            val prefixLen = when {
                input.startsWith("### ") -> 4
                input.startsWith("## ") -> 3
                input.startsWith("# ") -> 2
                input.startsWith("- ") -> 2
                input.startsWith("1. ") -> 3
                input.startsWith("[] ") -> 3
                input.startsWith("> ") -> 2
                else -> 3
            }
            val p = MarkdownBlock.Paragraph(id = "b1", text = input)
            val res = BlockEditorOperations.tryApplyMarkdownShortcut(listOf(p), "b1", input, prefixLen)
            assertNotNull("Expected shortcut to match for '$input'", res)
            assertTrue("Predicate failed for '$input': ${res!!.blocks[0]}", predicate(res.blocks[0]))
        }

        val dividerStart = MarkdownBlock.Paragraph(id = "d1", text = "---")
        val divRes = BlockEditorOperations.tryApplyMarkdownShortcut(listOf(dividerStart), "d1", "---", 3)
        assertNotNull(divRes)
        assertEquals(2, divRes!!.blocks.size)
        assertTrue(divRes.blocks[0] is MarkdownBlock.Divider)
        assertTrue(divRes.blocks[1] is MarkdownBlock.Paragraph)
    }

    @Test
    fun indentAndOutdentAdjustDepthAndRenumberCorrectly() {
        val b1 = MarkdownBlock.NumberedItem(id = "n1", depth = 0, text = "One")
        val b2 = MarkdownBlock.NumberedItem(id = "n2", depth = 0, text = "Two")
        val b3 = MarkdownBlock.NumberedItem(id = "n3", depth = 0, text = "Three")

        val indented = BlockEditorOperations.indentBlock(listOf(b1, b2, b3), "n2")
        assertEquals(1, (indented[1] as MarkdownBlock.NumberedItem).depth)
        assertEquals(1, (indented[0] as MarkdownBlock.NumberedItem).displayNumber)
        assertEquals(1, (indented[1] as MarkdownBlock.NumberedItem).displayNumber)
        assertEquals(2, (indented[2] as MarkdownBlock.NumberedItem).displayNumber)

        val outdented = BlockEditorOperations.outdentBlock(indented, "n2")
        assertEquals(0, (outdented[1] as MarkdownBlock.NumberedItem).depth)
        assertEquals(2, (outdented[1] as MarkdownBlock.NumberedItem).displayNumber)
        assertEquals(3, (outdented[2] as MarkdownBlock.NumberedItem).displayNumber)
    }

    @Test
    fun convertBlockPreservesIdAndTogglesTypes() {
        val p = MarkdownBlock.Paragraph(id = "x1", text = "/h2")
        val res = BlockEditorOperations.convertBlock(
            blocks = listOf(p),
            blockId = "x1",
            target = BlockTargetType.HEADING_2,
            clearSlashCommand = true,
        )
        assertEquals(1, res.blocks.size)
        val h2 = res.blocks[0] as MarkdownBlock.Heading
        assertEquals("x1", h2.id)
        assertEquals(2, h2.level)
        assertEquals("", h2.text)
    }
}
