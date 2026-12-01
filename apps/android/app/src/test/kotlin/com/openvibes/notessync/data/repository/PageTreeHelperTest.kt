package com.openvibes.notessync.data.repository

import com.openvibes.notessync.data.local.FtsQuerySanitizer
import com.openvibes.notessync.data.local.PageEntity
import com.openvibes.notessync.util.ConflictTitleHelper
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PageTreeHelperTest {

    private fun page(
        id: String,
        parentId: String? = null,
        title: String = id,
        sortOrder: Double = 1024.0,
        deletedAt: String? = null,
        createdAt: String = "2026-12-01T10:00:00.000Z",
    ) = PageEntity(
        id = id,
        parentId = parentId,
        title = title,
        icon = null,
        content = "",
        sortOrder = sortOrder,
        isFavorite = false,
        createdAt = createdAt,
        updatedAt = createdAt,
        deletedAt = deletedAt,
        purged = false,
        rev = 1,
        seq = 1,
        baseRev = 1,
        dirty = false,
        localVersion = 0,
        syncError = null,
    )

    @Test
    fun trashingParentHidesChildrenInActiveTreeWhilePreservingChildDeletedAtNull() {
        val root = page("root", deletedAt = "2026-12-01T11:00:00.000Z")
        val child = page("child", parentId = "root", deletedAt = null)
        val grandchild = page("grand", parentId = "child", deletedAt = null)
        val healthy = page("healthy", parentId = null, deletedAt = null)

        val active = PageTreeHelper.activePages(listOf(root, child, grandchild, healthy))
        assertEquals(listOf("healthy"), active.map { it.id })
    }

    @Test
    fun buildTreeRespectsSortOrderThenCreatedAtThenId() {
        val p1 = page("b", sortOrder = 1024.0, createdAt = "2026-12-01T10:00:00.000Z")
        val p2 = page("a", sortOrder = 1024.0, createdAt = "2026-12-01T10:00:00.000Z")
        val p3 = page("c", sortOrder = 512.0, createdAt = "2026-12-01T12:00:00.000Z")

        val tree = PageTreeHelper.buildTree(listOf(p1, p2, p3))
        assertEquals(listOf("c", "a", "b"), tree.map { it.page.id })
    }

    @Test
    fun collectSubtreeIdsPreventsMovingUnderOwnDescendant() {
        val a = page("a")
        val b = page("b", parentId = "a")
        val c = page("c", parentId = "b")
        val other = page("other")

        val subtree = PageTreeHelper.collectSubtreeIds(listOf(a, b, c, other), "a")
        assertEquals(setOf("a", "b", "c"), subtree)
    }

    @Test
    fun ftsQuerySanitizerHandlesPunctuationAndOperatorsSafely() {
        assertEquals("\"sub\"* \"page\"*", FtsQuerySanitizer.toFtsMatchQuery("sub-page!"))
        assertEquals("\"project\"* \"v1\"*", FtsQuerySanitizer.toFtsMatchQuery("project: \"v1\""))
        assertNull(FtsQuerySanitizer.toFtsMatchQuery("--- /// !!!"))
    }

    @Test
    fun conflictTitleHelperDetectsAndStripsConflictSuffix() {
        assertTrue(ConflictTitleHelper.isConflictCopy("Ideas (conflict copy)"))
        assertTrue(ConflictTitleHelper.isConflictCopy("(conflict copy)"))
        assertFalse(ConflictTitleHelper.isConflictCopy("Ideas"))
        assertEquals("Ideas", ConflictTitleHelper.stripConflictSuffix("Ideas (conflict copy)"))
        assertEquals("", ConflictTitleHelper.stripConflictSuffix("(conflict copy)"))
    }

    @Test
    fun buildSnippetStripsBlockAndInlineMarkdownSyntax() {
        val markdown = """
            # Roadmap

            Ship **bold**, *italic*, `code`, ~~old~~, [Docs](https://example.com) and [Note](page://123).

            1. First item
            - [x] Done task

            > [!TIP]
            > Keep it simple

            ---

            ![Diagram](https://example.com/diagram.png)
        """.trimIndent() + "\n"

        val snippet = PageTreeHelper.buildSnippet(markdown, maxLength = 300)
        assertEquals(
            "Roadmap Ship bold, italic, code, old, Docs and Note. First item Done task Keep it simple Diagram",
            snippet,
        )
    }
}
