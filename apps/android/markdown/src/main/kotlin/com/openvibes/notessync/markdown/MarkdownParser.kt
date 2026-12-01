package com.openvibes.notessync.markdown

object MarkdownParser {
    private val HEADING_REGEX = Regex("""^(#{1,3})(?: (.*))?$""")
    private val NUMBERED_REGEX = Regex("""^(\d+)\.(?: (.*))?$""")
    private val CALLOUT_HEADER_REGEX = Regex("""^\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]\s*$""")
    private val IMAGE_REGEX = Regex("""^!\[([^\]]*)\]\(([^)]+)\)$""")
    private val TABLE_DELIMITER_REGEX = Regex("""^\s*\|?(?:\s*:?-{3,}:?\s*\|)+\s*(?::?-{3,}:?\s*\|?)?\s*$""")

    fun parse(markdown: String): List<MarkdownBlock> {
        if (markdown.isEmpty()) return emptyList()

        val normalized = markdown.replace("\r\n", "\n")
        val rawLines = normalized.split("\n")
        val lines = if (rawLines.isNotEmpty() && rawLines.last().isEmpty()) {
            rawLines.dropLast(1)
        } else {
            rawLines
        }

        if (lines.all { it.isBlank() }) return emptyList()

        val blocks = mutableListOf<MarkdownBlock>()
        val indentStack = mutableListOf<Pair<Int, Int>>() // (rawSpaces, depth)
        var previousWasListItem = false
        var blankLineSinceListItem = false

        var i = 0
        while (i < lines.size) {
            val line = lines[i]

            if (line.isBlank()) {
                if (previousWasListItem) {
                    blankLineSinceListItem = true
                }
                indentStack.clear()
                i++
                continue
            }

            // 1. Fenced code block
            if (line.startsWith("```")) {
                val language = line.removePrefix("```").trim()
                val codeLines = mutableListOf<String>()
                i++
                while (i < lines.size && lines[i].trim() != "```") {
                    codeLines.add(lines[i])
                    i++
                }
                if (i < lines.size && lines[i].trim() == "```") {
                    i++
                }
                blocks.add(MarkdownBlock.Code(language = language, code = codeLines.joinToString("\n")))
                previousWasListItem = false
                blankLineSinceListItem = false
                indentStack.clear()
                continue
            }

            // 2. Divider
            if (line.trim() == "---") {
                blocks.add(MarkdownBlock.Divider())
                i++
                previousWasListItem = false
                blankLineSinceListItem = false
                indentStack.clear()
                continue
            }

            // 3. Heading 1..3
            val headingMatch = HEADING_REGEX.matchEntire(line)
            if (headingMatch != null) {
                val level = headingMatch.groupValues[1].length
                val text = headingMatch.groupValues[2]
                blocks.add(MarkdownBlock.Heading(level = level, text = text))
                i++
                previousWasListItem = false
                blankLineSinceListItem = false
                indentStack.clear()
                continue
            }

            // 4. Callout or Quote
            if (line.startsWith(">")) {
                val firstStripped = stripQuotePrefix(line)
                val calloutMatch = CALLOUT_HEADER_REGEX.matchEntire(firstStripped)
                if (calloutMatch != null) {
                    val calloutType = CalloutType.valueOf(calloutMatch.groupValues[1])
                    val bodyLines = mutableListOf<String>()
                    i++
                    while (i < lines.size && lines[i].startsWith(">")) {
                        val stripped = stripQuotePrefix(lines[i])
                        if (CALLOUT_HEADER_REGEX.matches(stripped)) break
                        bodyLines.add(stripped)
                        i++
                    }
                    blocks.add(MarkdownBlock.Callout(type = calloutType, text = bodyLines.joinToString("\n")))
                } else {
                    val quoteLines = mutableListOf(firstStripped)
                    i++
                    while (i < lines.size && lines[i].startsWith(">")) {
                        val stripped = stripQuotePrefix(lines[i])
                        if (CALLOUT_HEADER_REGEX.matches(stripped)) break
                        quoteLines.add(stripped)
                        i++
                    }
                    blocks.add(MarkdownBlock.Quote(text = quoteLines.joinToString("\n")))
                }
                previousWasListItem = false
                blankLineSinceListItem = false
                indentStack.clear()
                continue
            }

            // 5. List items (todo, bullet, numbered)
            val parsedList = tryParseListItem(
                line = line,
                indentStack = indentStack,
                blankLineBefore = previousWasListItem && blankLineSinceListItem,
            )
            if (parsedList != null) {
                blocks.add(parsedList)
                i++
                previousWasListItem = true
                blankLineSinceListItem = false
                continue
            }

            // 6. Standalone image
            val imageMatch = IMAGE_REGEX.matchEntire(line.trim())
            if (imageMatch != null) {
                blocks.add(
                    MarkdownBlock.Image(
                        alt = imageMatch.groupValues[1],
                        url = imageMatch.groupValues[2],
                    )
                )
                i++
                previousWasListItem = false
                blankLineSinceListItem = false
                indentStack.clear()
                continue
            }

            // 7. GFM pipe table
            if (isTableRow(line) && i + 1 < lines.size && isTableDelimiter(lines[i + 1])) {
                val tableLines = mutableListOf<String>()
                while (i < lines.size && lines[i].isNotBlank() && isTableRow(lines[i])) {
                    tableLines.add(lines[i])
                    i++
                }
                blocks.add(MarkdownBlock.Table(rawMarkdown = tableLines.joinToString("\n")))
                previousWasListItem = false
                blankLineSinceListItem = false
                indentStack.clear()
                continue
            }

            // 8. Paragraph (consecutive non-blank lines not starting another block)
            val paragraphLines = mutableListOf(line)
            i++
            while (i < lines.size && lines[i].isNotBlank() && !isBlockStarter(lines, i)) {
                paragraphLines.add(lines[i])
                i++
            }
            blocks.add(MarkdownBlock.Paragraph(text = paragraphLines.joinToString("\n")))
            previousWasListItem = false
            blankLineSinceListItem = false
            indentStack.clear()
        }

        return BlockEditorOperations.renumberListItems(blocks)
    }

    private fun stripQuotePrefix(line: String): String = when {
        line.startsWith("> ") -> line.substring(2)
        line == ">" -> ""
        else -> line.removePrefix(">")
    }

    private fun tryParseListItem(
        line: String,
        indentStack: MutableList<Pair<Int, Int>>,
        blankLineBefore: Boolean,
    ): MarkdownBlock.ListItem? {
        val leadingSpaces = line.indexOfFirst { it != ' ' }.let { if (it == -1) line.length else it }
        val rest = line.substring(leadingSpaces)

        val itemKind: Int // 0 = todo, 1 = bullet, 2 = numbered
        var todoChecked = false
        var itemText = ""

        when {
            rest.startsWith("- [ ] ") -> {
                itemKind = 0
                todoChecked = false
                itemText = rest.removePrefix("- [ ] ")
            }
            rest == "- [ ]" -> {
                itemKind = 0
                todoChecked = false
                itemText = ""
            }
            rest.startsWith("- [x] ") || rest.startsWith("- [X] ") -> {
                itemKind = 0
                todoChecked = true
                itemText = rest.substring(6)
            }
            rest == "- [x]" || rest == "- [X]" -> {
                itemKind = 0
                todoChecked = true
                itemText = ""
            }
            rest.startsWith("- ") -> {
                itemKind = 1
                itemText = rest.removePrefix("- ")
            }
            rest == "-" -> {
                itemKind = 1
                itemText = ""
            }
            else -> {
                val numMatch = NUMBERED_REGEX.matchEntire(rest) ?: return null
                itemKind = 2
                itemText = numMatch.groupValues[2]
            }
        }

        val depth = resolveDepth(leadingSpaces, indentStack)
        return when (itemKind) {
            0 -> MarkdownBlock.TodoItem(
                depth = depth,
                checked = todoChecked,
                text = itemText,
                blankLineBefore = blankLineBefore,
            )
            1 -> MarkdownBlock.BulletItem(
                depth = depth,
                text = itemText,
                blankLineBefore = blankLineBefore,
            )
            else -> MarkdownBlock.NumberedItem(
                depth = depth,
                text = itemText,
                blankLineBefore = blankLineBefore,
            )
        }
    }

    private fun resolveDepth(
        leadingSpaces: Int,
        indentStack: MutableList<Pair<Int, Int>>,
    ): Int {
        if (leadingSpaces == 0) {
            indentStack.clear()
            indentStack.add(0 to 0)
            return 0
        }

        while (indentStack.isNotEmpty() && indentStack.last().first > leadingSpaces) {
            indentStack.removeAt(indentStack.lastIndex)
        }

        return when {
            indentStack.isEmpty() -> {
                indentStack.add(leadingSpaces to 0)
                0
            }
            indentStack.last().first == leadingSpaces -> indentStack.last().second
            else -> {
                val nextDepth = indentStack.last().second + 1
                indentStack.add(leadingSpaces to nextDepth)
                nextDepth
            }
        }
    }

    private fun isTableRow(line: String): Boolean {
        val trimmed = line.trim()
        return trimmed.startsWith("|") && trimmed.length >= 2
    }

    private fun isTableDelimiter(line: String): Boolean =
        line.contains("-") && line.contains("|") && TABLE_DELIMITER_REGEX.matches(line)

    private fun isBlockStarter(lines: List<String>, index: Int): Boolean {
        val line = lines[index]
        if (line.startsWith("```")) return true
        if (line.trim() == "---") return true
        if (HEADING_REGEX.matches(line)) return true
        if (line.startsWith(">")) return true
        if (IMAGE_REGEX.matches(line.trim())) return true
        if (isTableRow(line) && index + 1 < lines.size && isTableDelimiter(lines[index + 1])) return true

        val leadingSpaces = line.indexOfFirst { it != ' ' }.let { if (it == -1) line.length else it }
        val rest = line.substring(leadingSpaces)
        if (rest.startsWith("- ") || rest == "-") return true
        if (NUMBERED_REGEX.matches(rest)) return true
        return false
    }
}
