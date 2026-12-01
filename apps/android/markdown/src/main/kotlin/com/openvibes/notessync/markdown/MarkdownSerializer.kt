package com.openvibes.notessync.markdown

object MarkdownSerializer {
    private data class ListLevelState(
        val depth: Int,
        val indentSpaces: Int,
        val markerWidth: Int,
    )

    fun serialize(blocks: List<MarkdownBlock>): String {
        val serializable = blocks.filterNot { it is MarkdownBlock.Paragraph && it.text.trimEnd().isEmpty() }
        if (serializable.isEmpty()) return ""

        val sb = StringBuilder()
        val levelStack = mutableListOf<ListLevelState>()
        val numberedCounters = mutableMapOf<Int, Int>()
        var previousBlock: MarkdownBlock? = null

        for (block in serializable) {
            if (previousBlock != null) {
                val stayTight = previousBlock is MarkdownBlock.ListItem &&
                    block is MarkdownBlock.ListItem &&
                    !block.blankLineBefore
                if (stayTight) {
                    sb.append('\n')
                } else {
                    sb.append("\n\n")
                    levelStack.clear()
                    numberedCounters.clear()
                }
            }

            when (block) {
                is MarkdownBlock.Heading -> {
                    val hashes = "#".repeat(block.level)
                    val clean = block.text.trimEnd()
                    if (clean.isEmpty()) {
                        sb.append(hashes)
                    } else {
                        sb.append(hashes).append(' ').append(clean)
                    }
                    levelStack.clear()
                    numberedCounters.clear()
                }

                is MarkdownBlock.Paragraph -> {
                    sb.append(trimLinesEnd(block.text))
                    levelStack.clear()
                    numberedCounters.clear()
                }

                is MarkdownBlock.ListItem -> {
                    serializeListItem(block, sb, levelStack, numberedCounters)
                }

                is MarkdownBlock.Quote -> {
                    val lines = block.text.split("\n")
                    lines.forEachIndexed { idx, line ->
                        if (idx > 0) sb.append('\n')
                        val trimmed = line.trimEnd()
                        if (trimmed.isEmpty()) {
                            sb.append('>')
                        } else {
                            sb.append("> ").append(trimmed)
                        }
                    }
                    levelStack.clear()
                    numberedCounters.clear()
                }

                is MarkdownBlock.Callout -> {
                    sb.append("> [!").append(block.type.name).append(']')
                    val lines = block.text.split("\n")
                    if (block.text.isNotEmpty() || lines.size > 1) {
                        for (line in lines) {
                            sb.append('\n')
                            val trimmed = line.trimEnd()
                            if (trimmed.isEmpty()) {
                                sb.append('>')
                            } else {
                                sb.append("> ").append(trimmed)
                            }
                        }
                    }
                    levelStack.clear()
                    numberedCounters.clear()
                }

                is MarkdownBlock.Code -> {
                    val lang = block.language.trim()
                    sb.append("```").append(lang).append('\n')
                    if (block.code.isNotEmpty()) {
                        sb.append(block.code).append('\n')
                    }
                    sb.append("```")
                    levelStack.clear()
                    numberedCounters.clear()
                }

                is MarkdownBlock.Divider -> {
                    sb.append("---")
                    levelStack.clear()
                    numberedCounters.clear()
                }

                is MarkdownBlock.Image -> {
                    sb.append("![").append(block.alt.trim()).append("](").append(block.url.trim()).append(')')
                    levelStack.clear()
                    numberedCounters.clear()
                }

                is MarkdownBlock.Table -> {
                    sb.append(trimLinesEnd(block.rawMarkdown))
                    levelStack.clear()
                    numberedCounters.clear()
                }
            }

            previousBlock = block
        }

        sb.append('\n')
        return sb.toString()
    }

    private fun serializeListItem(
        item: MarkdownBlock.ListItem,
        sb: StringBuilder,
        levelStack: MutableList<ListLevelState>,
        numberedCounters: MutableMap<Int, Int>,
    ) {
        val targetDepth = item.depth.coerceAtLeast(0)

        // Reset counters for any deeper levels when returning up
        val deeperKeys = numberedCounters.keys.filter { it > targetDepth }
        deeperKeys.forEach { numberedCounters.remove(it) }

        while (levelStack.isNotEmpty() && levelStack.last().depth >= targetDepth) {
            levelStack.removeAt(levelStack.lastIndex)
        }

        val indentSpaces = if (targetDepth == 0 || levelStack.isEmpty()) {
            0
        } else {
            val parent = levelStack.last()
            parent.indentSpaces + parent.markerWidth
        }

        val indent = " ".repeat(indentSpaces)
        val cleanText = item.text.trimEnd()

        val markerWidth = when (item) {
            is MarkdownBlock.BulletItem -> {
                numberedCounters.remove(targetDepth)
                sb.append(indent)
                if (cleanText.isEmpty()) sb.append('-') else sb.append("- ").append(cleanText)
                2
            }
            is MarkdownBlock.NumberedItem -> {
                val number = (numberedCounters[targetDepth] ?: 0) + 1
                numberedCounters[targetDepth] = number
                sb.append(indent)
                if (cleanText.isEmpty()) sb.append(number).append('.') else sb.append(number).append(". ").append(cleanText)
                number.toString().length + 2
            }
            is MarkdownBlock.TodoItem -> {
                numberedCounters.remove(targetDepth)
                val check = if (item.checked) "[x]" else "[ ]"
                sb.append(indent)
                if (cleanText.isEmpty()) sb.append("- ").append(check) else sb.append("- ").append(check).append(' ').append(cleanText)
                2
            }
        }
        levelStack.add(ListLevelState(depth = targetDepth, indentSpaces = indentSpaces, markerWidth = markerWidth))
    }

    private fun trimLinesEnd(text: String): String =
        text.split("\n").joinToString("\n") { it.trimEnd() }
}
