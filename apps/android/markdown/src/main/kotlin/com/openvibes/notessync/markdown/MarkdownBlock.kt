package com.openvibes.notessync.markdown

import java.util.UUID

fun newBlockId(): String = UUID.randomUUID().toString()

enum class CalloutType(val label: String) {
    NOTE("Note"),
    TIP("Tip"),
    IMPORTANT("Important"),
    WARNING("Warning"),
    CAUTION("Caution"),
}

sealed class MarkdownBlock {
    abstract val id: String

    data class Heading(
        override val id: String = newBlockId(),
        val level: Int,
        val text: String = "",
    ) : MarkdownBlock() {
        init {
            require(level in 1..3) { "Heading level must be 1..3, got $level" }
        }
    }

    data class Paragraph(
        override val id: String = newBlockId(),
        val text: String = "",
    ) : MarkdownBlock()

    sealed class ListItem : MarkdownBlock() {
        abstract val depth: Int
        abstract val text: String
        abstract val blankLineBefore: Boolean
    }

    data class BulletItem(
        override val id: String = newBlockId(),
        override val depth: Int = 0,
        override val text: String = "",
        override val blankLineBefore: Boolean = false,
    ) : ListItem()

    data class NumberedItem(
        override val id: String = newBlockId(),
        override val depth: Int = 0,
        override val text: String = "",
        val displayNumber: Int = 1,
        override val blankLineBefore: Boolean = false,
    ) : ListItem()

    data class TodoItem(
        override val id: String = newBlockId(),
        override val depth: Int = 0,
        val checked: Boolean = false,
        override val text: String = "",
        override val blankLineBefore: Boolean = false,
    ) : ListItem()

    data class Quote(
        override val id: String = newBlockId(),
        val text: String = "",
    ) : MarkdownBlock()

    data class Callout(
        override val id: String = newBlockId(),
        val type: CalloutType = CalloutType.NOTE,
        val text: String = "",
    ) : MarkdownBlock()

    data class Code(
        override val id: String = newBlockId(),
        val language: String = "",
        val code: String = "",
    ) : MarkdownBlock()

    data class Divider(
        override val id: String = newBlockId(),
    ) : MarkdownBlock()

    data class Image(
        override val id: String = newBlockId(),
        val alt: String = "",
        val url: String = "",
    ) : MarkdownBlock()

    data class Table(
        override val id: String = newBlockId(),
        val rawMarkdown: String = "",
    ) : MarkdownBlock()
}

fun MarkdownBlock.editableText(): String? = when (this) {
    is MarkdownBlock.Heading -> text
    is MarkdownBlock.Paragraph -> text
    is MarkdownBlock.BulletItem -> text
    is MarkdownBlock.NumberedItem -> text
    is MarkdownBlock.TodoItem -> text
    is MarkdownBlock.Quote -> text
    is MarkdownBlock.Callout -> text
    is MarkdownBlock.Code -> code
    is MarkdownBlock.Table -> rawMarkdown
    is MarkdownBlock.Divider, is MarkdownBlock.Image -> null
}

/** The same block with another id (ids are editor-only keys and never serialized). */
fun MarkdownBlock.withId(newId: String): MarkdownBlock = when (this) {
    is MarkdownBlock.Heading -> copy(id = newId)
    is MarkdownBlock.Paragraph -> copy(id = newId)
    is MarkdownBlock.BulletItem -> copy(id = newId)
    is MarkdownBlock.NumberedItem -> copy(id = newId)
    is MarkdownBlock.TodoItem -> copy(id = newId)
    is MarkdownBlock.Quote -> copy(id = newId)
    is MarkdownBlock.Callout -> copy(id = newId)
    is MarkdownBlock.Code -> copy(id = newId)
    is MarkdownBlock.Divider -> copy(id = newId)
    is MarkdownBlock.Image -> copy(id = newId)
    is MarkdownBlock.Table -> copy(id = newId)
}

fun MarkdownBlock.withEditableText(newText: String): MarkdownBlock = when (this) {
    is MarkdownBlock.Heading -> copy(text = newText)
    is MarkdownBlock.Paragraph -> copy(text = newText)
    is MarkdownBlock.BulletItem -> copy(text = newText)
    is MarkdownBlock.NumberedItem -> copy(text = newText)
    is MarkdownBlock.TodoItem -> copy(text = newText)
    is MarkdownBlock.Quote -> copy(text = newText)
    is MarkdownBlock.Callout -> copy(text = newText)
    is MarkdownBlock.Code -> copy(code = newText)
    is MarkdownBlock.Table -> copy(rawMarkdown = newText)
    is MarkdownBlock.Divider, is MarkdownBlock.Image -> this
}
