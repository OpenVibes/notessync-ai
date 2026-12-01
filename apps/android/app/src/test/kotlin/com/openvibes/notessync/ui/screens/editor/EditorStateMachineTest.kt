package com.openvibes.notessync.ui.screens.editor

import androidx.compose.ui.text.TextRange
import com.openvibes.notessync.markdown.BlockTargetType
import com.openvibes.notessync.markdown.MarkdownBlock
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class EditorStateMachineTest {

    @Test
    fun enterThenImmediateTypingInOldFieldCarriesFirstCharacterToNewBlock() {
        val p1 = MarkdownBlock.Paragraph(id = "p1", text = "First line")
        var state = EditorDocumentState(
            blocks = listOf(p1),
            focusedBlockId = "p1",
            selections = mapOf("p1" to TextRange(10)),
        )

        // 1. User presses Enter (IME sends "\n")
        val afterEnter = EditorStateMachine.onBlockValueChange(
            state = state,
            blockId = "p1",
            newText = "First line\n",
            newSelection = TextRange(11),
            newComposition = null,
        )
        state = afterEnter.state
        assertEquals(2, state.blocks.size)
        val p2Id = state.focusedBlockId!!
        assertTrue(p2Id != "p1")
        assertEquals("p1", state.focusHandoff?.fromBlockId)

        // 2. Before new block takes IME focus, first keystroke "N" lands in old field ("First line\nN" or "First lineN")
        val afterLateN = EditorStateMachine.onBlockValueChange(
            state = state,
            blockId = "p1",
            newText = "First line\nN",
            newSelection = TextRange(12),
            newComposition = null,
        )
        state = afterLateN.state
        assertEquals("First line", (state.blocks[0] as MarkdownBlock.Paragraph).text)
        assertEquals("N", (state.blocks[1] as MarkdownBlock.Paragraph).text)
        assertEquals(p2Id, state.focusedBlockId)
        assertEquals(TextRange(1), state.selections[p2Id])

        // 3. New block confirms focus, subsequent typing "ew line" goes straight to p2
        state = EditorStateMachine.onFocusConfirmed(state, p2Id)
        assertNull(state.focusHandoff)

        state = EditorStateMachine.onBlockValueChange(
            state = state,
            blockId = p2Id,
            newText = "New line",
            newSelection = TextRange(8),
            newComposition = null,
        ).state
        assertEquals("New line", (state.blocks[1] as MarkdownBlock.Paragraph).text)
    }

    @Test
    fun enterMidParagraphThenLateTypingPreservesSuffixInNewBlock() {
        val p1 = MarkdownBlock.Paragraph(id = "p1", text = "Hello world")
        var state = EditorDocumentState(
            blocks = listOf(p1),
            focusedBlockId = "p1",
            selections = mapOf("p1" to TextRange(5)),
        )

        state = EditorStateMachine.onEnterKeyPressed(state, "p1").state
        val p2Id = state.focusedBlockId!!
        assertEquals("Hello", (state.blocks[0] as MarkdownBlock.Paragraph).text)
        assertEquals(" world", (state.blocks[1] as MarkdownBlock.Paragraph).text)

        // Late keystroke "X" arrives on p1 while IME still held "Hello world"
        state = EditorStateMachine.onBlockValueChange(
            state = state,
            blockId = "p1",
            newText = "HelloX world",
            newSelection = TextRange(6),
            newComposition = null,
        ).state

        assertEquals("Hello", (state.blocks[0] as MarkdownBlock.Paragraph).text)
        assertEquals("X world", (state.blocks[1] as MarkdownBlock.Paragraph).text)
        assertEquals(TextRange(1), state.selections[p2Id])
    }

    @Test
    fun backspaceMergeCarriesLateKeystrokeToMergedPreviousBlock() {
        val p1 = MarkdownBlock.Paragraph(id = "p1", text = "Hello")
        val p2 = MarkdownBlock.Paragraph(id = "p2", text = " world")
        var state = EditorDocumentState(
            blocks = listOf(p1, p2),
            focusedBlockId = "p2",
            selections = mapOf("p2" to TextRange(0)),
        )

        val (out, handled) = EditorStateMachine.onBackspaceAtStart(state, "p2")
        assertTrue(handled)
        state = out.state
        assertEquals(1, state.blocks.size)
        assertEquals("p1", state.focusedBlockId)
        assertEquals("Hello world", (state.blocks[0] as MarkdownBlock.Paragraph).text)
        assertEquals(TextRange(5), state.selections["p1"])

        // Late keystroke arrives on disposed p2 before p1 finishes focusing
        state = EditorStateMachine.onBlockValueChange(
            state = state,
            blockId = "p2",
            newText = "! world",
            newSelection = TextRange(1),
            newComposition = null,
        ).state

        assertEquals("Hello! world", (state.blocks[0] as MarkdownBlock.Paragraph).text)
        assertEquals(TextRange(6), state.selections["p1"])
    }

    @Test
    fun slashMenuConversionCarriesImmediateTypingIntoConvertedHeading() {
        val p1 = MarkdownBlock.Paragraph(id = "p1", text = "/h1")
        var state = EditorDocumentState(
            blocks = listOf(p1),
            focusedBlockId = "p1",
            selections = mapOf("p1" to TextRange(3)),
        )

        state = EditorStateMachine.convertFocusedBlock(
            state = state,
            target = BlockTargetType.HEADING_1,
            clearSlashCommand = true,
        ).state

        val h1 = state.blocks[0] as MarkdownBlock.Heading
        assertEquals(1, h1.level)
        assertEquals("", h1.text)
        assertEquals("p1", state.focusedBlockId)

        // Late character typed while IME still held "/h1"
        state = EditorStateMachine.onBlockValueChange(
            state = state,
            blockId = "p1",
            newText = "/h1T",
            newSelection = TextRange(4),
            newComposition = null,
        ).state

        assertEquals("T", (state.blocks[0] as MarkdownBlock.Heading).text)
        assertEquals(TextRange(1), state.selections["p1"])
    }

    @Test
    fun staleEchoAfterBulletShortcutIsIgnored() {
        var state = EditorDocumentState(
            blocks = listOf(MarkdownBlock.Paragraph(id = "p1", text = "")),
            focusedBlockId = "p1",
            selections = mapOf("p1" to TextRange(0)),
        )
        state = EditorStateMachine.onBlockValueChange(state, "p1", "-", TextRange(1), null).state
        state = EditorStateMachine.onBlockValueChange(state, "p1", "- ", TextRange(2), null).state
        assertTrue(state.blocks[0] is MarkdownBlock.BulletItem)
        assertEquals("", (state.blocks[0] as MarkdownBlock.BulletItem).text)

        // The field reports its old text once more before it shows the converted (empty) block.
        val echo = EditorStateMachine.onBlockValueChange(state, "p1", "- ", TextRange(2), null)
        state = echo.state
        assertEquals("", (state.blocks[0] as MarkdownBlock.BulletItem).text)
        assertTrue(!echo.contentChanged)

        // Typing continues either from the echoed text or from the converted block's empty text.
        state = EditorStateMachine.onBlockValueChange(state, "p1", "- o", TextRange(3), null).state
        assertEquals("o", (state.blocks[0] as MarkdownBlock.BulletItem).text)
        state = EditorStateMachine.onBlockValueChange(state, "p1", "on", TextRange(2), null).state
        assertEquals("on", (state.blocks[0] as MarkdownBlock.BulletItem).text)
    }
}
