package com.openvibes.notessync.ui.screens.editor

import androidx.compose.ui.text.TextRange
import com.openvibes.notessync.markdown.BlockEditorOperations
import com.openvibes.notessync.markdown.BlockTargetType
import com.openvibes.notessync.markdown.EditorEditResult
import com.openvibes.notessync.markdown.MarkdownBlock
import com.openvibes.notessync.markdown.editableText

data class FocusHandoff(
    val fromBlockId: String,
    val toBlockId: String,
    val preTransitionFromText: String,
    val postTransitionFromText: String,
    val splitCursorInPre: Int = 0,
    val lastObservedFromText: String? = null,
    val sameIdTypeChanged: Boolean = false,
)

data class EditorDocumentState(
    val blocks: List<MarkdownBlock> = listOf(MarkdownBlock.Paragraph(text = "")),
    val focusedBlockId: String? = null,
    val selections: Map<String, TextRange> = emptyMap(),
    val compositions: Map<String, TextRange?> = emptyMap(),
    val focusHandoff: FocusHandoff? = null,
)

data class EditorTransitionOutput(
    val state: EditorDocumentState,
    val contentChanged: Boolean,
)

object EditorStateMachine {

    fun onFocusBlock(
        state: EditorDocumentState,
        blockId: String?,
        cursorAtEnd: Boolean = false,
    ): EditorDocumentState {
        if (blockId == null) {
            return state.copy(focusedBlockId = null, focusHandoff = null)
        }
        val targetText = state.blocks.find { it.id == blockId }?.editableText().orEmpty()
        val updatedSelections = if (cursorAtEnd && !state.selections.containsKey(blockId)) {
            state.selections + (blockId to TextRange(targetText.length))
        } else {
            state.selections
        }
        val clearedHandoff = if (state.focusHandoff?.toBlockId == blockId || state.focusHandoff?.fromBlockId != blockId) {
            null
        } else {
            state.focusHandoff
        }
        return state.copy(
            focusedBlockId = blockId,
            selections = updatedSelections,
            focusHandoff = clearedHandoff,
        )
    }

    fun onFocusConfirmed(
        state: EditorDocumentState,
        blockId: String,
    ): EditorDocumentState {
        val handoff = state.focusHandoff
        val nextHandoff = if (handoff != null && handoff.toBlockId == blockId) null else handoff
        return state.copy(
            focusedBlockId = blockId,
            focusHandoff = nextHandoff,
        )
    }

    fun onBlockValueChange(
        state: EditorDocumentState,
        blockId: String,
        newText: String,
        newSelection: TextRange,
        newComposition: TextRange?,
    ): EditorTransitionOutput {
        val handoff = state.focusHandoff

        // Carry over late IME input that arrived in the old field right after Enter split,
        // Backspace merge, or block-type conversion before the target block claimed IME input.
        if (handoff != null && handoff.fromBlockId == blockId) {
            if (!handoff.sameIdTypeChanged && state.focusedBlockId == handoff.toBlockId) {
                val delta = extractCarryOverText(handoff, newText)
                if (delta.isNotEmpty()) {
                    val updatedHandoff = handoff.copy(lastObservedFromText = newText)
                    return applyCarryOverIntoTarget(
                        state = state.copy(focusHandoff = updatedHandoff),
                        targetBlockId = handoff.toBlockId,
                        insertedText = delta,
                    )
                }
                // Stale reset/no-op callback on old block: ignore without stealing focus back
                return EditorTransitionOutput(state, contentChanged = false)
            }

            if (handoff.sameIdTypeChanged && blockId == handoff.toBlockId) {
                val currentText = state.blocks.find { it.id == blockId }?.editableText().orEmpty()
                val oldBaseline = handoff.lastObservedFromText ?: handoff.preTransitionFromText
                if (newText == oldBaseline && currentText != oldBaseline) {
                    // The text field echoes its pre-conversion text (e.g. "- " right after the bullet
                    // shortcut fired) before it picks up the converted block's text. Ignore the echo,
                    // or the shortcut characters end up inside the new block ("- - one").
                    return EditorTransitionOutput(state, contentChanged = false)
                }
                if (oldBaseline != currentText && newText.startsWith(oldBaseline) && newText.length > oldBaseline.length) {
                    val delta = newText.removePrefix(oldBaseline)
                    val updatedHandoff = handoff.copy(lastObservedFromText = newText)
                    return applyCarryOverIntoTarget(
                        state = state.copy(focusHandoff = updatedHandoff),
                        targetBlockId = blockId,
                        insertedText = delta,
                    )
                }
            }
        }

        val currentBlock = state.blocks.find { it.id == blockId }
            ?: return EditorTransitionOutput(state, contentChanged = false)
        val oldText = currentBlock.editableText()
            ?: return EditorTransitionOutput(state, contentChanged = false)

        // Detect Enter typed via virtual keyboard in non-code/table blocks
        if (currentBlock !is MarkdownBlock.Code &&
            currentBlock !is MarkdownBlock.Table &&
            newSelection.collapsed &&
            newSelection.start > 0 &&
            newSelection.start <= newText.length &&
            newText[newSelection.start - 1] == '\n' &&
            newText.count { it == '\n' } == oldText.count { it == '\n' } + 1
        ) {
            val splitCursor = newSelection.start - 1
            val cleaned = newText.removeRange(splitCursor, splitCursor + 1)
            val preSplit = BlockEditorOperations.updateBlockText(state.blocks, blockId, cleaned)
            val result = BlockEditorOperations.splitBlock(preSplit, blockId, splitCursor)
            val nextState = applyEditResult(
                state = state,
                result = result,
                fromBlockId = blockId,
                preFromText = cleaned,
                splitCursor = splitCursor,
            )
            return EditorTransitionOutput(nextState, contentChanged = true)
        }

        // Check Markdown shortcuts when text changes with collapsed cursor
        if (newText != oldText && newSelection.collapsed) {
            val shortcutRes = BlockEditorOperations.tryApplyMarkdownShortcut(
                blocks = state.blocks,
                blockId = blockId,
                newText = newText,
                cursorOffset = newSelection.start,
            )
            if (shortcutRes != null) {
                val nextState = applyEditResult(
                    state = state,
                    result = shortcutRes,
                    fromBlockId = blockId,
                    preFromText = newText,
                    splitCursor = newSelection.start,
                )
                return EditorTransitionOutput(nextState, contentChanged = true)
            }
        }

        val updatedBlocks = BlockEditorOperations.updateBlockText(state.blocks, blockId, newText)
        val clearedHandoff = if (state.focusHandoff?.toBlockId == blockId && newText != oldText) {
            null
        } else {
            state.focusHandoff
        }
        val nextState = state.copy(
            blocks = updatedBlocks,
            focusedBlockId = blockId,
            selections = state.selections + (blockId to newSelection),
            compositions = state.compositions + (blockId to newComposition),
            focusHandoff = clearedHandoff,
        )
        return EditorTransitionOutput(nextState, contentChanged = newText != oldText)
    }

    fun onEnterKeyPressed(state: EditorDocumentState, blockId: String): EditorTransitionOutput {
        val currentText = state.blocks.find { it.id == blockId }?.editableText().orEmpty()
        val cursor = state.selections[blockId]?.start?.coerceIn(0, currentText.length) ?: 0
        val result = BlockEditorOperations.splitBlock(state.blocks, blockId, cursor)
        val nextState = applyEditResult(
            state = state,
            result = result,
            fromBlockId = blockId,
            preFromText = currentText,
            splitCursor = cursor,
        )
        return EditorTransitionOutput(nextState, contentChanged = true)
    }

    fun onBackspaceAtStart(state: EditorDocumentState, blockId: String): Pair<EditorTransitionOutput, Boolean> {
        val selection = state.selections[blockId] ?: TextRange.Zero
        if (!selection.collapsed || selection.start != 0) {
            return EditorTransitionOutput(state, contentChanged = false) to false
        }
        val index = state.blocks.indexOfFirst { it.id == blockId }
        if (index == -1) return EditorTransitionOutput(state, contentChanged = false) to false
        if (index == 0 && state.blocks[0] is MarkdownBlock.Paragraph) {
            return EditorTransitionOutput(state, contentChanged = false) to false
        }

        val preText = state.blocks[index].editableText().orEmpty()
        val result = BlockEditorOperations.mergeWithPrevious(state.blocks, blockId)
        val nextState = applyEditResult(
            state = state,
            result = result,
            fromBlockId = blockId,
            preFromText = preText,
            splitCursor = 0,
        )
        return EditorTransitionOutput(nextState, contentChanged = true) to true
    }

    fun convertFocusedBlock(
        state: EditorDocumentState,
        target: BlockTargetType,
        clearSlashCommand: Boolean = false,
        imageUrl: String = "https://",
        imageAlt: String = "Image",
    ): EditorTransitionOutput {
        val fid = state.focusedBlockId ?: state.blocks.lastOrNull()?.id
            ?: return EditorTransitionOutput(state, contentChanged = false)
        val preText = state.blocks.find { it.id == fid }?.editableText().orEmpty()
        val result = BlockEditorOperations.convertBlock(
            blocks = state.blocks,
            blockId = fid,
            target = target,
            clearSlashCommand = clearSlashCommand,
            imageUrl = imageUrl,
            imageAlt = imageAlt,
        )
        val nextState = applyEditResult(
            state = state,
            result = result,
            fromBlockId = fid,
            preFromText = preText,
            splitCursor = 0,
        )
        return EditorTransitionOutput(nextState, contentChanged = true)
    }

    fun applyEditResult(
        state: EditorDocumentState,
        result: EditorEditResult,
        fromBlockId: String? = null,
        preFromText: String = "",
        splitCursor: Int = 0,
    ): EditorDocumentState {
        val handoff = if (fromBlockId != null) {
            val postFromText = result.blocks.find { it.id == fromBlockId }?.editableText().orEmpty()
            val oldBlockType = state.blocks.find { it.id == fromBlockId }?.let { it::class }
            val newBlockType = result.blocks.find { it.id == result.focusedBlockId }?.let { it::class }
            val sameIdTypeChanged = fromBlockId == result.focusedBlockId && oldBlockType != newBlockType
            if (fromBlockId != result.focusedBlockId || sameIdTypeChanged) {
                FocusHandoff(
                    fromBlockId = fromBlockId,
                    toBlockId = result.focusedBlockId,
                    preTransitionFromText = preFromText,
                    postTransitionFromText = postFromText,
                    splitCursorInPre = splitCursor,
                    lastObservedFromText = null,
                    sameIdTypeChanged = sameIdTypeChanged,
                )
            } else {
                null
            }
        } else {
            null
        }

        return state.copy(
            blocks = result.blocks,
            focusedBlockId = result.focusedBlockId,
            selections = state.selections + (result.focusedBlockId to TextRange(result.cursorOffset)),
            compositions = state.compositions + (result.focusedBlockId to null),
            focusHandoff = handoff,
        )
    }

    private fun applyCarryOverIntoTarget(
        state: EditorDocumentState,
        targetBlockId: String,
        insertedText: String,
    ): EditorTransitionOutput {
        val targetBlock = state.blocks.find { it.id == targetBlockId }
            ?: return EditorTransitionOutput(state, contentChanged = false)
        val currentTargetText = targetBlock.editableText()
            ?: return EditorTransitionOutput(state, contentChanged = false)
        val sel = state.selections[targetBlockId] ?: TextRange(currentTargetText.length)
        val start = sel.min.coerceIn(0, currentTargetText.length)
        val end = sel.max.coerceIn(start, currentTargetText.length)

        val updatedText = currentTargetText.substring(0, start) + insertedText + currentTargetText.substring(end)
        val newCursor = TextRange(start + insertedText.length)

        // Check Markdown shortcuts on the carried-over text too (e.g. Enter then "# ")
        val shortcutRes = BlockEditorOperations.tryApplyMarkdownShortcut(
            blocks = state.blocks,
            blockId = targetBlockId,
            newText = updatedText,
            cursorOffset = newCursor.start,
        )
        if (shortcutRes != null) {
            val next = applyEditResult(
                state = state,
                result = shortcutRes,
                fromBlockId = targetBlockId,
                preFromText = updatedText,
                splitCursor = newCursor.start,
            )
            return EditorTransitionOutput(next, contentChanged = true)
        }

        val updatedBlocks = BlockEditorOperations.updateBlockText(state.blocks, targetBlockId, updatedText)
        return EditorTransitionOutput(
            state = state.copy(
                blocks = updatedBlocks,
                focusedBlockId = targetBlockId,
                selections = state.selections + (targetBlockId to newCursor),
                compositions = state.compositions + (targetBlockId to null),
            ),
            contentChanged = true,
        )
    }

    private fun extractCarryOverText(handoff: FocusHandoff, observed: String): String {
        val prevObserved = handoff.lastObservedFromText
        if (prevObserved != null) {
            val ins = diffInsertedSubstring(prevObserved, observed)
            if (ins.isNotEmpty()) return ins
        }

        // Normalize a stale un-stripped newline at splitCursorInPre if IME buffered "\n" before split recomposition
        val normalizedObserved = if (
            handoff.splitCursorInPre in 0 until observed.length &&
            observed[handoff.splitCursorInPre] == '\n' &&
            observed.removeRange(handoff.splitCursorInPre, handoff.splitCursorInPre + 1)
                .startsWith(handoff.preTransitionFromText.take(handoff.splitCursorInPre))
        ) {
            observed.removeRange(handoff.splitCursorInPre, handoff.splitCursorInPre + 1)
        } else {
            observed
        }

        val insAfter = diffInsertedSubstring(handoff.postTransitionFromText, normalizedObserved)
        val insBefore = diffInsertedSubstring(handoff.preTransitionFromText, normalizedObserved)

        return when {
            insBefore.isNotEmpty() &&
                isPureInsertion(handoff.preTransitionFromText, normalizedObserved) &&
                (!isPureInsertion(handoff.postTransitionFromText, normalizedObserved) || insBefore.length <= insAfter.length) -> insBefore
            isPureInsertion(handoff.postTransitionFromText, normalizedObserved) -> insAfter
            else -> insBefore
        }
    }

    private fun isPureInsertion(base: String, updated: String): Boolean {
        if (updated.length <= base.length) return false
        var prefix = 0
        while (prefix < base.length && base[prefix] == updated[prefix]) prefix++
        var suffix = 0
        while (suffix < base.length - prefix &&
            base[base.length - 1 - suffix] == updated[updated.length - 1 - suffix]
        ) {
            suffix++
        }
        return prefix + suffix == base.length
    }

    private fun diffInsertedSubstring(base: String, updated: String): String {
        if (updated.length <= base.length) return ""
        var prefix = 0
        while (prefix < base.length && base[prefix] == updated[prefix]) {
            prefix++
        }
        var suffix = 0
        while (suffix < base.length - prefix &&
            suffix < updated.length - prefix &&
            base[base.length - 1 - suffix] == updated[updated.length - 1 - suffix]
        ) {
            suffix++
        }
        val end = (updated.length - suffix).coerceAtLeast(prefix)
        return updated.substring(prefix, end)
    }
}
