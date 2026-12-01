package com.openvibes.notessync.markdown

sealed class InlineNode {
    data class Text(val text: String) : InlineNode()
    data class Bold(val children: List<InlineNode>) : InlineNode()
    data class Italic(val children: List<InlineNode>) : InlineNode()
    data class Strike(val children: List<InlineNode>) : InlineNode()
    data class Code(val code: String) : InlineNode()
    data class Link(
        val text: String,
        val url: String,
        val isPageLink: Boolean = url.startsWith("page://"),
    ) : InlineNode()
}

object InlineMarkdownParser {
    fun parse(text: String): List<InlineNode> {
        if (text.isEmpty()) return emptyList()
        return parseRange(text, 0, text.length)
    }

    private fun parseRange(src: String, start: Int, end: Int): List<InlineNode> {
        val nodes = mutableListOf<InlineNode>()
        val buffer = StringBuilder()
        var i = start

        fun flushBuffer() {
            if (buffer.isNotEmpty()) {
                nodes.add(InlineNode.Text(buffer.toString()))
                buffer.setLength(0)
            }
        }

        while (i < end) {
            when {
                src[i] == '`' -> {
                    val close = src.indexOf('`', i + 1)
                    if (close in (i + 1) until end) {
                        flushBuffer()
                        nodes.add(InlineNode.Code(src.substring(i + 1, close)))
                        i = close + 1
                    } else {
                        buffer.append('`')
                        i++
                    }
                }

                src[i] == '[' -> {
                    val linkMatch = tryParseLink(src, i, end)
                    if (linkMatch != null) {
                        flushBuffer()
                        nodes.add(linkMatch.first)
                        i = linkMatch.second
                    } else {
                        buffer.append('[')
                        i++
                    }
                }

                i + 1 < end && src[i] == '*' && src[i + 1] == '*' -> {
                    val close = findClosingMarker(src, "**", i + 2, end)
                    if (close != -1 && close > i + 2) {
                        flushBuffer()
                        nodes.add(InlineNode.Bold(parseRange(src, i + 2, close)))
                        i = close + 2
                    } else {
                        buffer.append("**")
                        i += 2
                    }
                }

                i + 1 < end && src[i] == '~' && src[i + 1] == '~' -> {
                    val close = findClosingMarker(src, "~~", i + 2, end)
                    if (close != -1 && close > i + 2) {
                        flushBuffer()
                        nodes.add(InlineNode.Strike(parseRange(src, i + 2, close)))
                        i = close + 2
                    } else {
                        buffer.append("~~")
                        i += 2
                    }
                }

                src[i] == '*' -> {
                    val close = findClosingSingleAsterisk(src, i + 1, end)
                    if (close != -1 && close > i + 1) {
                        flushBuffer()
                        nodes.add(InlineNode.Italic(parseRange(src, i + 1, close)))
                        i = close + 1
                    } else {
                        buffer.append('*')
                        i++
                    }
                }

                else -> {
                    buffer.append(src[i])
                    i++
                }
            }
        }

        flushBuffer()
        return nodes
    }

    private fun tryParseLink(src: String, start: Int, end: Int): Pair<InlineNode.Link, Int>? {
        val closeBracket = src.indexOf(']', start + 1)
        if (closeBracket == -1 || closeBracket + 1 >= end || src[closeBracket + 1] != '(') {
            return null
        }
        val closeParen = src.indexOf(')', closeBracket + 2)
        if (closeParen == -1 || closeParen >= end) return null

        val label = src.substring(start + 1, closeBracket)
        val url = src.substring(closeBracket + 2, closeParen)
        if (url.isBlank() || url.contains('\n')) return null
        return InlineNode.Link(text = label, url = url) to (closeParen + 1)
    }

    private fun findClosingMarker(src: String, marker: String, from: Int, end: Int): Int {
        var idx = from
        while (idx <= end - marker.length) {
            if (src[idx] == '`') {
                val closeCode = src.indexOf('`', idx + 1)
                if (closeCode in (idx + 1) until end) {
                    idx = closeCode + 1
                    continue
                }
            }
            if (src.startsWith(marker, idx)) {
                return idx
            }
            idx++
        }
        return -1
    }

    private fun findClosingSingleAsterisk(src: String, from: Int, end: Int): Int {
        var idx = from
        while (idx < end) {
            if (src[idx] == '`') {
                val closeCode = src.indexOf('`', idx + 1)
                if (closeCode in (idx + 1) until end) {
                    idx = closeCode + 1
                    continue
                }
            }
            if (src[idx] == '*') {
                // Skip '**' only if it opens bold rather than closing italic inside '**bold *italic***'
                if (idx + 1 < end && src[idx + 1] == '*') {
                    // Check if there's an odd number of asterisks (e.g., *italic*** inside bold)
                    if (idx + 2 < end && src[idx + 2] == '*') {
                        return idx
                    }
                    idx += 2
                    continue
                }
                return idx
            }
            idx++
        }
        return -1
    }
}
