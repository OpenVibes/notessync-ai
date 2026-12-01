package com.openvibes.notessync.data.repository

import com.openvibes.notessync.data.local.PageEntity
import com.openvibes.notessync.markdown.InlineMarkdownParser
import com.openvibes.notessync.markdown.InlineNode
import com.openvibes.notessync.markdown.MarkdownBlock
import com.openvibes.notessync.markdown.MarkdownParser
import com.openvibes.notessync.util.ConflictTitleHelper

data class PageTreeNode(
    val page: PageEntity,
    val depth: Int,
    val isConflict: Boolean,
    val children: List<PageTreeNode>,
)

object PageTreeHelper {
    val PAGE_ORDER_COMPARATOR: Comparator<PageEntity> =
        compareBy<PageEntity>({ it.sortOrder }, { it.createdAt }, { it.id })

    fun activePages(allNonPurged: List<PageEntity>): List<PageEntity> {
        val hiddenIds = hiddenTrashedSubtreeIds(allNonPurged)
        return allNonPurged.filter { !it.purged && it.id !in hiddenIds }
    }

    fun trashedPages(allNonPurged: List<PageEntity>): List<PageEntity> =
        allNonPurged
            .filter { !it.purged && it.deletedAt != null }
            .sortedByDescending { it.deletedAt ?: "" }

    fun hiddenTrashedSubtreeIds(allPages: List<PageEntity>): Set<String> {
        val childrenMap = allPages.groupBy { it.parentId }
        val hidden = HashSet<String>()
        val queue = ArrayDeque<String>()

        for (page in allPages) {
            if (page.purged || page.deletedAt != null) {
                if (hidden.add(page.id)) {
                    queue.add(page.id)
                }
            }
        }

        while (queue.isNotEmpty()) {
            val id = queue.removeFirst()
            for (child in childrenMap[id].orEmpty()) {
                if (hidden.add(child.id)) {
                    queue.add(child.id)
                }
            }
        }
        return hidden
    }

    fun buildTree(activePages: List<PageEntity>): List<PageTreeNode> {
        val activeIds = activePages.map { it.id }.toSet()
        val childrenByParent = activePages.groupBy { page ->
            val pid = page.parentId
            if (pid != null && pid in activeIds) pid else null
        }

        val visited = HashSet<String>()

        fun buildNode(page: PageEntity, depth: Int): PageTreeNode {
            visited.add(page.id)
            val childEntities = childrenByParent[page.id]
                .orEmpty()
                .sortedWith(PAGE_ORDER_COMPARATOR)
                .filter { it.id !in visited }

            return PageTreeNode(
                page = page,
                depth = depth,
                isConflict = ConflictTitleHelper.isConflictCopy(page.title),
                children = childEntities.map { buildNode(it, depth + 1) },
            )
        }

        val roots = childrenByParent[null]
            .orEmpty()
            .sortedWith(PAGE_ORDER_COMPARATOR)

        return roots.map { buildNode(it, 0) }
    }

    fun collectSubtreeIds(allPages: List<PageEntity>, rootId: String): Set<String> {
        val childrenByParent = allPages.groupBy { it.parentId }
        val result = LinkedHashSet<String>()
        val queue = ArrayDeque<String>()
        result.add(rootId)
        queue.add(rootId)
        while (queue.isNotEmpty()) {
            val current = queue.removeFirst()
            for (child in childrenByParent[current].orEmpty()) {
                if (result.add(child.id)) {
                    queue.add(child.id)
                }
            }
        }
        return result
    }

    fun nextAppendSortOrder(siblings: List<PageEntity>): Double {
        if (siblings.isEmpty()) return 1024.0
        return siblings.maxOf { it.sortOrder } + 1024.0
    }

    fun buildSnippet(content: String, query: String? = null, maxLength: Int = 110): String {
        val plain = MarkdownParser.parse(content)
            .mapNotNull { block -> blockToPlainText(block).takeIf { it.isNotBlank() } }
            .joinToString(" ")
            .replace(Regex("""\s+"""), " ")
            .trim()

        if (plain.isEmpty()) return ""
        if (plain.length <= maxLength) return plain

        if (!query.isNullOrBlank()) {
            val idx = plain.indexOf(query.trim(), ignoreCase = true)
            if (idx > 20) {
                val start = (idx - 25).coerceAtLeast(0)
                val end = (start + maxLength).coerceAtMost(plain.length)
                val prefix = if (start > 0) "…" else ""
                val suffix = if (end < plain.length) "…" else ""
                return prefix + plain.substring(start, end).trim() + suffix
            }
        }
        return plain.take(maxLength).trimEnd() + "…"
    }

    private fun blockToPlainText(block: MarkdownBlock): String = when (block) {
        is MarkdownBlock.Heading -> stripInlineMarkdown(block.text)
        is MarkdownBlock.Paragraph -> stripInlineMarkdown(block.text)
        is MarkdownBlock.BulletItem -> stripInlineMarkdown(block.text)
        is MarkdownBlock.NumberedItem -> stripInlineMarkdown(block.text)
        is MarkdownBlock.TodoItem -> stripInlineMarkdown(block.text)
        is MarkdownBlock.Quote -> stripInlineMarkdown(block.text)
        is MarkdownBlock.Callout -> stripInlineMarkdown(block.text)
        is MarkdownBlock.Code -> block.code
        is MarkdownBlock.Image -> block.alt
        is MarkdownBlock.Divider -> ""
        is MarkdownBlock.Table -> block.rawMarkdown
            .lineSequence()
            .filterNot { line ->
                val t = line.trim()
                t.contains("---") && t.replace("|", "").replace("-", "").replace(":", "").isBlank()
            }
            .flatMap { line ->
                line.split('|').map { stripInlineMarkdown(it.trim()) }.filter { it.isNotEmpty() }
            }
            .joinToString(" ")
    }

    fun stripInlineMarkdown(text: String): String {
        if (text.isEmpty()) return ""
        val sb = StringBuilder()
        fun appendNodes(nodes: List<InlineNode>) {
            for (node in nodes) {
                when (node) {
                    is InlineNode.Text -> sb.append(node.text)
                    is InlineNode.Bold -> appendNodes(node.children)
                    is InlineNode.Italic -> appendNodes(node.children)
                    is InlineNode.Strike -> appendNodes(node.children)
                    is InlineNode.Code -> sb.append(node.code)
                    is InlineNode.Link -> sb.append(node.text.ifBlank { node.url })
                }
            }
        }
        appendNodes(InlineMarkdownParser.parse(text))
        return sb.toString()
    }

    fun breadcrumbsFor(pageId: String, pagesById: Map<String, PageEntity>): List<PageEntity> {
        val chain = mutableListOf<PageEntity>()
        val seen = HashSet<String>()
        var current = pagesById[pageId]?.parentId?.let { pagesById[it] }
        while (current != null && seen.add(current.id)) {
            chain.add(current)
            current = current.parentId?.let { pagesById[it] }
        }
        return chain.reversed()
    }
}
