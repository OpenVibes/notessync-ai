package com.openvibes.notessync.markdown

enum class BlockTargetType(
    val title: String,
    val subtitle: String,
    val shortcut: String,
) {
    PARAGRAPH("Text", "Plain paragraph", "text"),
    HEADING_1("Heading 1", "Large section title", "#"),
    HEADING_2("Heading 2", "Medium section title", "##"),
    HEADING_3("Heading 3", "Small section title", "###"),
    BULLET("Bulleted list", "Simple bullet item", "-"),
    NUMBERED("Numbered list", "Ordered list item", "1."),
    TODO("To-do list", "Track tasks with a checkbox", "[]"),
    QUOTE("Quote", "Capture a quote", ">"),
    CALLOUT_NOTE("Callout (Note)", "Highlighted note box", "!note"),
    CALLOUT_TIP("Callout (Tip)", "Helpful tip box", "!tip"),
    CALLOUT_WARNING("Callout (Warning)", "Warning alert box", "!warning"),
    CALLOUT_IMPORTANT("Callout (Important)", "Important callout box", "!important"),
    CALLOUT_CAUTION("Callout (Caution)", "Caution alert box", "!caution"),
    CODE("Code", "Monospace code snippet", "```"),
    DIVIDER("Divider", "Visual horizontal separator", "---"),
    IMAGE("Image", "Embed an image by URL", "![]()"),
}

data class EditorEditResult(
    val blocks: List<MarkdownBlock>,
    val focusedBlockId: String,
    val cursorOffset: Int,
)

object BlockEditorOperations {
    private val NUMBERED_SHORTCUT = Regex("""^(\d+)\. (.*)$""")

    fun renumberListItems(blocks: List<MarkdownBlock>): List<MarkdownBlock> {
        val counters = mutableMapOf<Int, Int>()
        var previousWasList = false

        return blocks.map { block ->
            if (block !is MarkdownBlock.ListItem) {
                counters.clear()
                previousWasList = false
                block
            } else {
                if (previousWasList && block.blankLineBefore) {
                    counters.clear()
                }
                val deeperKeys = counters.keys.filter { it > block.depth }
                deeperKeys.forEach { counters.remove(it) }

                val updated = when (block) {
                    is MarkdownBlock.NumberedItem -> {
                        val next = (counters[block.depth] ?: 0) + 1
                        counters[block.depth] = next
                        if (block.displayNumber == next) block else block.copy(displayNumber = next)
                    }
                    is MarkdownBlock.BulletItem, is MarkdownBlock.TodoItem -> {
                        counters.remove(block.depth)
                        block
                    }
                }
                previousWasList = true
                updated
            }
        }
    }

    fun updateBlockText(
        blocks: List<MarkdownBlock>,
        blockId: String,
        newText: String,
    ): List<MarkdownBlock> {
        return blocks.map { block ->
            if (block.id == blockId) block.withEditableText(newText) else block
        }
    }

    fun splitBlock(
        blocks: List<MarkdownBlock>,
        blockId: String,
        cursorOffset: Int,
    ): EditorEditResult {
        val index = blocks.indexOfFirst { it.id == blockId }
        if (index == -1) {
            val fallbackId = blocks.firstOrNull()?.id ?: newBlockId()
            return EditorEditResult(blocks, fallbackId, 0)
        }

        val current = blocks[index]
        val mutable = blocks.toMutableList()

        when (current) {
            is MarkdownBlock.ListItem -> {
                val safeCursor = cursorOffset.coerceIn(0, current.text.length)
                if (current.text.isEmpty()) {
                    // Enter on an empty list item ends the list (converts to paragraph)
                    val replacement = MarkdownBlock.Paragraph(id = current.id, text = "")
                    mutable[index] = replacement
                    return EditorEditResult(renumberListItems(mutable), replacement.id, 0)
                }
                val before = current.text.substring(0, safeCursor)
                val after = current.text.substring(safeCursor)
                val updatedCurrent = current.withEditableText(before)
                val nextItem = when (current) {
                    is MarkdownBlock.BulletItem -> MarkdownBlock.BulletItem(depth = current.depth, text = after)
                    is MarkdownBlock.NumberedItem -> MarkdownBlock.NumberedItem(depth = current.depth, text = after)
                    is MarkdownBlock.TodoItem -> MarkdownBlock.TodoItem(depth = current.depth, checked = false, text = after)
                }
                mutable[index] = updatedCurrent
                mutable.add(index + 1, nextItem)
                return EditorEditResult(renumberListItems(mutable), nextItem.id, 0)
            }

            is MarkdownBlock.Heading -> {
                val safeCursor = cursorOffset.coerceIn(0, current.text.length)
                val before = current.text.substring(0, safeCursor)
                val after = current.text.substring(safeCursor)
                mutable[index] = current.copy(text = before)
                val next = MarkdownBlock.Paragraph(text = after)
                mutable.add(index + 1, next)
                return EditorEditResult(renumberListItems(mutable), next.id, 0)
            }

            is MarkdownBlock.Paragraph -> {
                val safeCursor = cursorOffset.coerceIn(0, current.text.length)
                val before = current.text.substring(0, safeCursor)
                val after = current.text.substring(safeCursor)
                mutable[index] = current.copy(text = before)
                val next = MarkdownBlock.Paragraph(text = after)
                mutable.add(index + 1, next)
                return EditorEditResult(renumberListItems(mutable), next.id, 0)
            }

            is MarkdownBlock.Quote -> {
                val safeCursor = cursorOffset.coerceIn(0, current.text.length)
                if (safeCursor == current.text.length && current.text.endsWith("\n")) {
                    mutable[index] = current.copy(text = current.text.dropLast(1))
                    val next = MarkdownBlock.Paragraph(text = "")
                    mutable.add(index + 1, next)
                    return EditorEditResult(renumberListItems(mutable), next.id, 0)
                }
                val updated = current.text.substring(0, safeCursor) + "\n" + current.text.substring(safeCursor)
                mutable[index] = current.copy(text = updated)
                return EditorEditResult(renumberListItems(mutable), current.id, safeCursor + 1)
            }

            is MarkdownBlock.Callout -> {
                val safeCursor = cursorOffset.coerceIn(0, current.text.length)
                if (safeCursor == current.text.length && current.text.endsWith("\n")) {
                    mutable[index] = current.copy(text = current.text.dropLast(1))
                    val next = MarkdownBlock.Paragraph(text = "")
                    mutable.add(index + 1, next)
                    return EditorEditResult(renumberListItems(mutable), next.id, 0)
                }
                val updated = current.text.substring(0, safeCursor) + "\n" + current.text.substring(safeCursor)
                mutable[index] = current.copy(text = updated)
                return EditorEditResult(renumberListItems(mutable), current.id, safeCursor + 1)
            }

            is MarkdownBlock.Code -> {
                val safeCursor = cursorOffset.coerceIn(0, current.code.length)
                val updated = current.code.substring(0, safeCursor) + "\n" + current.code.substring(safeCursor)
                mutable[index] = current.copy(code = updated)
                return EditorEditResult(renumberListItems(mutable), current.id, safeCursor + 1)
            }

            is MarkdownBlock.Table -> {
                val safeCursor = cursorOffset.coerceIn(0, current.rawMarkdown.length)
                val updated = current.rawMarkdown.substring(0, safeCursor) + "\n" + current.rawMarkdown.substring(safeCursor)
                mutable[index] = current.copy(rawMarkdown = updated)
                return EditorEditResult(renumberListItems(mutable), current.id, safeCursor + 1)
            }

            is MarkdownBlock.Divider, is MarkdownBlock.Image -> {
                val next = MarkdownBlock.Paragraph(text = "")
                mutable.add(index + 1, next)
                return EditorEditResult(renumberListItems(mutable), next.id, 0)
            }
        }
    }

    fun mergeWithPrevious(
        blocks: List<MarkdownBlock>,
        blockId: String,
    ): EditorEditResult {
        val index = blocks.indexOfFirst { it.id == blockId }
        if (index == -1) {
            val fallbackId = blocks.firstOrNull()?.id ?: newBlockId()
            return EditorEditResult(blocks, fallbackId, 0)
        }

        val current = blocks[index]
        val mutable = blocks.toMutableList()

        // Step 1: Outdent nested list item
        if (current is MarkdownBlock.ListItem && current.depth > 0) {
            val outdented = when (current) {
                is MarkdownBlock.BulletItem -> current.copy(depth = current.depth - 1)
                is MarkdownBlock.NumberedItem -> current.copy(depth = current.depth - 1)
                is MarkdownBlock.TodoItem -> current.copy(depth = current.depth - 1)
            }
            mutable[index] = outdented
            return EditorEditResult(renumberListItems(mutable), current.id, 0)
        }

        // Step 2: Backspace at start of styled non-paragraph block converts it to a paragraph first
        if (current !is MarkdownBlock.Paragraph &&
            current !is MarkdownBlock.Code &&
            current !is MarkdownBlock.Table &&
            current !is MarkdownBlock.Divider &&
            current !is MarkdownBlock.Image
        ) {
            val text = current.editableText() ?: ""
            val para = MarkdownBlock.Paragraph(id = current.id, text = text)
            mutable[index] = para
            return EditorEditResult(renumberListItems(mutable), para.id, 0)
        }

        // Step 3: Code/Table empty -> convert to Paragraph or delete
        if ((current is MarkdownBlock.Code && current.code.isEmpty()) ||
            (current is MarkdownBlock.Table && current.rawMarkdown.isEmpty())
        ) {
            val para = MarkdownBlock.Paragraph(id = current.id, text = "")
            mutable[index] = para
            return EditorEditResult(renumberListItems(mutable), para.id, 0)
        }

        // Step 4: First block cannot merge upwards
        if (index == 0) {
            return EditorEditResult(blocks, current.id, 0)
        }

        val prev = mutable[index - 1]
        val currentText = current.editableText() ?: ""

        if (currentText.isEmpty()) {
            mutable.removeAt(index)
            val prevTextLen = prev.editableText()?.length ?: 0
            return EditorEditResult(renumberListItems(mutable), prev.id, prevTextLen)
        }

        val prevText = prev.editableText()
        if (prevText != null) {
            val joinOffset = prevText.length
            mutable[index - 1] = prev.withEditableText(prevText + currentText)
            mutable.removeAt(index)
            return EditorEditResult(renumberListItems(mutable), prev.id, joinOffset)
        }

        // Previous is Divider/Image: remove Divider/Image if non-text, keeping current
        mutable.removeAt(index - 1)
        return EditorEditResult(renumberListItems(mutable), current.id, 0)
    }

    fun tryApplyMarkdownShortcut(
        blocks: List<MarkdownBlock>,
        blockId: String,
        newText: String,
        cursorOffset: Int,
    ): EditorEditResult? {
        val index = blocks.indexOfFirst { it.id == blockId }
        if (index == -1) return null
        val current = blocks[index]

        if (current is MarkdownBlock.Code || current is MarkdownBlock.Table ||
            current is MarkdownBlock.Divider || current is MarkdownBlock.Image
        ) {
            return null
        }

        val safeCursor = cursorOffset.coerceIn(0, newText.length)
        val prefix = newText.substring(0, safeCursor)
        val suffix = newText.substring(safeCursor)

        // Allow converting a BulletItem via `[ ] ` or `[x] ` at start into TodoItem
        if (current is MarkdownBlock.BulletItem) {
            val todoChecked = when (prefix) {
                "[] ", "[ ] " -> false
                "[x] ", "[X] " -> true
                else -> null
            }
            if (todoChecked != null) {
                val mutable = blocks.toMutableList()
                val todo = MarkdownBlock.TodoItem(
                    id = current.id,
                    depth = current.depth,
                    checked = todoChecked,
                    text = suffix,
                    blankLineBefore = current.blankLineBefore,
                )
                mutable[index] = todo
                return EditorEditResult(renumberListItems(mutable), todo.id, 0)
            }
            return null
        }

        if (current !is MarkdownBlock.Paragraph) return null

        val mutable = blocks.toMutableList()

        val converted: MarkdownBlock? = when {
            prefix == "# " -> MarkdownBlock.Heading(id = current.id, level = 1, text = suffix)
            prefix == "## " -> MarkdownBlock.Heading(id = current.id, level = 2, text = suffix)
            prefix == "### " -> MarkdownBlock.Heading(id = current.id, level = 3, text = suffix)
            prefix == "- " || prefix == "* " -> MarkdownBlock.BulletItem(id = current.id, depth = 0, text = suffix)
            prefix == "[] " || prefix == "[ ] " -> MarkdownBlock.TodoItem(id = current.id, depth = 0, checked = false, text = suffix)
            prefix == "[x] " || prefix == "[X] " -> MarkdownBlock.TodoItem(id = current.id, depth = 0, checked = true, text = suffix)
            prefix == "> " -> MarkdownBlock.Quote(id = current.id, text = suffix)
            prefix == "```" -> MarkdownBlock.Code(id = current.id, language = "", code = suffix)
            prefix.startsWith("```") && prefix.endsWith(" ") && prefix.length > 4 && !prefix.contains('\n') -> {
                val lang = prefix.removePrefix("```").trim()
                MarkdownBlock.Code(id = current.id, language = lang, code = suffix)
            }
            prefix == "---" && suffix.isEmpty() -> {
                mutable[index] = MarkdownBlock.Divider(id = current.id)
                val nextPara = MarkdownBlock.Paragraph(text = "")
                mutable.add(index + 1, nextPara)
                return EditorEditResult(renumberListItems(mutable), nextPara.id, 0)
            }
            else -> {
                val numMatch = NUMBERED_SHORTCUT.matchEntire(prefix)
                if (numMatch != null) {
                    MarkdownBlock.NumberedItem(id = current.id, depth = 0, text = suffix)
                } else {
                    null
                }
            }
        }

        if (converted == null) return null
        mutable[index] = converted
        return EditorEditResult(renumberListItems(mutable), converted.id, 0)
    }

    fun indentBlock(blocks: List<MarkdownBlock>, blockId: String): List<MarkdownBlock> {
        val index = blocks.indexOfFirst { it.id == blockId }
        if (index == -1) return blocks
        val current = blocks[index] as? MarkdownBlock.ListItem ?: return blocks
        val prevList = if (index > 0) blocks[index - 1] as? MarkdownBlock.ListItem else null
        val maxAllowedDepth = if (prevList != null) (prevList.depth + 1).coerceAtMost(8) else 0
        if (current.depth >= maxAllowedDepth) return blocks

        val mutable = blocks.toMutableList()
        mutable[index] = when (current) {
            is MarkdownBlock.BulletItem -> current.copy(depth = current.depth + 1)
            is MarkdownBlock.NumberedItem -> current.copy(depth = current.depth + 1)
            is MarkdownBlock.TodoItem -> current.copy(depth = current.depth + 1)
        }
        return renumberListItems(mutable)
    }

    fun outdentBlock(blocks: List<MarkdownBlock>, blockId: String): List<MarkdownBlock> {
        val index = blocks.indexOfFirst { it.id == blockId }
        if (index == -1) return blocks
        val current = blocks[index] as? MarkdownBlock.ListItem ?: return blocks
        if (current.depth <= 0) return blocks

        val mutable = blocks.toMutableList()
        mutable[index] = when (current) {
            is MarkdownBlock.BulletItem -> current.copy(depth = current.depth - 1)
            is MarkdownBlock.NumberedItem -> current.copy(depth = current.depth - 1)
            is MarkdownBlock.TodoItem -> current.copy(depth = current.depth - 1)
        }
        return renumberListItems(mutable)
    }

    fun toggleTodo(blocks: List<MarkdownBlock>, blockId: String): List<MarkdownBlock> {
        return blocks.map { block ->
            if (block is MarkdownBlock.TodoItem && block.id == blockId) {
                block.copy(checked = !block.checked)
            } else {
                block
            }
        }
    }

    fun convertBlock(
        blocks: List<MarkdownBlock>,
        blockId: String,
        target: BlockTargetType,
        clearSlashCommand: Boolean = false,
        imageUrl: String = "https://",
        imageAlt: String = "Image",
    ): EditorEditResult {
        val index = blocks.indexOfFirst { it.id == blockId }
        if (index == -1) {
            val fallbackId = blocks.firstOrNull()?.id ?: newBlockId()
            return EditorEditResult(blocks, fallbackId, 0)
        }

        val current = blocks[index]
        val rawText = current.editableText() ?: ""
        val keptText = if (clearSlashCommand) "" else rawText
        val mutable = blocks.toMutableList()

        val converted: MarkdownBlock = when (target) {
            BlockTargetType.PARAGRAPH -> MarkdownBlock.Paragraph(id = current.id, text = keptText)
            BlockTargetType.HEADING_1 -> MarkdownBlock.Heading(id = current.id, level = 1, text = keptText)
            BlockTargetType.HEADING_2 -> MarkdownBlock.Heading(id = current.id, level = 2, text = keptText)
            BlockTargetType.HEADING_3 -> MarkdownBlock.Heading(id = current.id, level = 3, text = keptText)
            BlockTargetType.BULLET -> MarkdownBlock.BulletItem(id = current.id, depth = (current as? MarkdownBlock.ListItem)?.depth ?: 0, text = keptText)
            BlockTargetType.NUMBERED -> MarkdownBlock.NumberedItem(id = current.id, depth = (current as? MarkdownBlock.ListItem)?.depth ?: 0, text = keptText)
            BlockTargetType.TODO -> MarkdownBlock.TodoItem(id = current.id, depth = (current as? MarkdownBlock.ListItem)?.depth ?: 0, checked = false, text = keptText)
            BlockTargetType.QUOTE -> MarkdownBlock.Quote(id = current.id, text = keptText)
            BlockTargetType.CALLOUT_NOTE -> MarkdownBlock.Callout(id = current.id, type = CalloutType.NOTE, text = keptText)
            BlockTargetType.CALLOUT_TIP -> MarkdownBlock.Callout(id = current.id, type = CalloutType.TIP, text = keptText)
            BlockTargetType.CALLOUT_WARNING -> MarkdownBlock.Callout(id = current.id, type = CalloutType.WARNING, text = keptText)
            BlockTargetType.CALLOUT_IMPORTANT -> MarkdownBlock.Callout(id = current.id, type = CalloutType.IMPORTANT, text = keptText)
            BlockTargetType.CALLOUT_CAUTION -> MarkdownBlock.Callout(id = current.id, type = CalloutType.CAUTION, text = keptText)
            BlockTargetType.CODE -> MarkdownBlock.Code(id = current.id, language = "", code = keptText)
            BlockTargetType.DIVIDER -> {
                mutable[index] = MarkdownBlock.Divider(id = current.id)
                val next = MarkdownBlock.Paragraph(text = "")
                mutable.add(index + 1, next)
                return EditorEditResult(renumberListItems(mutable), next.id, 0)
            }
            BlockTargetType.IMAGE -> {
                mutable[index] = MarkdownBlock.Image(id = current.id, alt = imageAlt, url = imageUrl)
                if (index == mutable.lastIndex) {
                    val next = MarkdownBlock.Paragraph(text = "")
                    mutable.add(next)
                    return EditorEditResult(renumberListItems(mutable), next.id, 0)
                }
                return EditorEditResult(renumberListItems(mutable), current.id, 0)
            }
        }

        mutable[index] = converted
        return EditorEditResult(renumberListItems(mutable), converted.id, keptText.length)
    }

    fun removeBlock(blocks: List<MarkdownBlock>, blockId: String): EditorEditResult {
        val index = blocks.indexOfFirst { it.id == blockId }
        if (index == -1) {
            val fallbackId = blocks.firstOrNull()?.id ?: newBlockId()
            return EditorEditResult(blocks, fallbackId, 0)
        }
        val mutable = blocks.toMutableList()
        mutable.removeAt(index)
        if (mutable.isEmpty()) {
            val emptyPara = MarkdownBlock.Paragraph(text = "")
            return EditorEditResult(listOf(emptyPara), emptyPara.id, 0)
        }
        val focusIdx = (index - 1).coerceAtLeast(0)
        val target = mutable[focusIdx]
        return EditorEditResult(renumberListItems(mutable), target.id, target.editableText()?.length ?: 0)
    }

    fun insertBlocksAfter(
        blocks: List<MarkdownBlock>,
        afterBlockId: String?,
        newBlocks: List<MarkdownBlock>,
    ): EditorEditResult {
        if (newBlocks.isEmpty()) {
            val focusId = afterBlockId ?: blocks.firstOrNull()?.id ?: newBlockId()
            return EditorEditResult(blocks, focusId, 0)
        }
        val mutable = blocks.toMutableList()
        val insertIndex = if (afterBlockId == null) {
            mutable.size
        } else {
            val idx = mutable.indexOfFirst { it.id == afterBlockId }
            if (idx == -1) mutable.size else idx + 1
        }
        mutable.addAll(insertIndex, newBlocks)
        val lastInserted = newBlocks.last()
        return EditorEditResult(
            renumberListItems(mutable),
            lastInserted.id,
            lastInserted.editableText()?.length ?: 0,
        )
    }
}
