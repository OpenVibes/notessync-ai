package com.openvibes.notessync.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.BrokenImage
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.Lightbulb
import androidx.compose.material.icons.outlined.PriorityHigh
import androidx.compose.material.icons.outlined.WarningAmber
import androidx.compose.material3.Checkbox
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withLink
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import coil.compose.SubcomposeAsyncImage
import coil.compose.SubcomposeAsyncImageContent
import java.net.URI
import com.openvibes.notessync.markdown.CalloutType
import com.openvibes.notessync.markdown.InlineMarkdownParser
import com.openvibes.notessync.markdown.InlineNode
import com.openvibes.notessync.markdown.MarkdownBlock
import com.openvibes.notessync.markdown.MarkdownParser

@Composable
fun buildInlineMarkdownAnnotatedString(
    rawText: String,
    onOpenPage: (String) -> Unit,
    onCitationClick: ((Int) -> Unit)? = null,
): AnnotatedString {
    val uriHandler = LocalUriHandler.current
    val linkColor = MaterialTheme.colorScheme.primary
    val codeBg = MaterialTheme.colorScheme.surfaceVariant
    val codeFg = MaterialTheme.colorScheme.onSurface
    val nodes = InlineMarkdownParser.parse(rawText)

    return buildAnnotatedString {
        fun appendNode(node: InlineNode) {
            when (node) {
                is InlineNode.Text -> {
                    if (onCitationClick != null) {
                        appendTextWithCitations(node.text, linkColor, onCitationClick)
                    } else {
                        append(node.text)
                    }
                }
                is InlineNode.Bold -> withStyle(SpanStyle(fontWeight = FontWeight.Bold)) {
                    node.children.forEach(::appendNode)
                }
                is InlineNode.Italic -> withStyle(SpanStyle(fontStyle = FontStyle.Italic)) {
                    node.children.forEach(::appendNode)
                }
                is InlineNode.Strike -> withStyle(SpanStyle(textDecoration = TextDecoration.LineThrough)) {
                    node.children.forEach(::appendNode)
                }
                is InlineNode.Code -> withStyle(
                    SpanStyle(
                        fontFamily = FontFamily.Monospace,
                        background = codeBg,
                        color = codeFg,
                    )
                ) {
                    append(" ${node.code} ")
                }
                is InlineNode.Link -> {
                    val styles = TextLinkStyles(
                        style = SpanStyle(
                            color = linkColor,
                            textDecoration = TextDecoration.Underline,
                            fontWeight = FontWeight.Medium,
                        )
                    )
                    if (node.isPageLink) {
                        val targetId = node.url.removePrefix("page://").trim()
                        withLink(
                            LinkAnnotation.Clickable(
                                tag = node.url,
                                styles = styles,
                                linkInteractionListener = { onOpenPage(targetId) },
                            )
                        ) {
                            append(node.text.ifBlank { "Page" })
                        }
                    } else {
                        withLink(
                            LinkAnnotation.Clickable(
                                tag = node.url,
                                styles = styles,
                                linkInteractionListener = {
                                    try {
                                        uriHandler.openUri(node.url)
                                    } catch (_: Exception) {
                                    }
                                },
                            )
                        ) {
                            append(node.text.ifBlank { node.url })
                        }
                    }
                }
            }
        }

        nodes.forEach(::appendNode)
    }
}

private val CITATION_REGEX = Regex("""\[(\d+)\]""")

private fun AnnotatedString.Builder.appendTextWithCitations(
    text: String,
    accentColor: Color,
    onCitationClick: (Int) -> Unit,
) {
    var cursor = 0
    for (match in CITATION_REGEX.findAll(text)) {
        if (match.range.first > cursor) {
            append(text.substring(cursor, match.range.first))
        }
        val num = match.groupValues[1].toIntOrNull()
        if (num != null) {
            withLink(
                LinkAnnotation.Clickable(
                    tag = "citation:$num",
                    styles = TextLinkStyles(
                        style = SpanStyle(
                            color = accentColor,
                            fontWeight = FontWeight.Bold,
                        )
                    ),
                    linkInteractionListener = { onCitationClick(num) },
                )
            ) {
                append(match.value)
            }
        } else {
            append(match.value)
        }
        cursor = match.range.last + 1
    }
    if (cursor < text.length) {
        append(text.substring(cursor))
    }
}

@Composable
fun HighlightedSnippetText(
    snippet: String,
    modifier: Modifier = Modifier,
    style: TextStyle = MaterialTheme.typography.bodyMedium,
) {
    val highlightBg = MaterialTheme.colorScheme.primaryContainer
    val highlightFg = MaterialTheme.colorScheme.onPrimaryContainer
    val annotated = buildAnnotatedString {
        var idx = 0
        while (idx < snippet.length) {
            val open = snippet.indexOf("<mark>", idx, ignoreCase = true)
            if (open == -1) {
                append(snippet.substring(idx))
                break
            }
            if (open > idx) {
                append(snippet.substring(idx, open))
            }
            val close = snippet.indexOf("</mark>", open + 6, ignoreCase = true)
            if (close == -1) {
                append(snippet.substring(open + 6))
                break
            }
            withStyle(
                SpanStyle(
                    background = highlightBg,
                    color = highlightFg,
                    fontWeight = FontWeight.SemiBold,
                )
            ) {
                append(snippet.substring(open + 6, close))
            }
            idx = close + 7
        }
    }
    Text(
        text = annotated,
        style = style,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = modifier,
    )
}

@Composable
fun RichMarkdownView(
    markdown: String,
    onOpenPage: (String) -> Unit,
    modifier: Modifier = Modifier,
    onCitationClick: ((Int) -> Unit)? = null,
) {
    val blocks = MarkdownParser.parse(markdown)
    Column(
        modifier = modifier,
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        for (block in blocks) {
            when (block) {
                is MarkdownBlock.Heading -> {
                    val textStyle = when (block.level) {
                        1 -> MaterialTheme.typography.headlineSmall
                        2 -> MaterialTheme.typography.titleLarge
                        else -> MaterialTheme.typography.titleMedium
                    }
                    Text(
                        text = buildInlineMarkdownAnnotatedString(block.text, onOpenPage, onCitationClick),
                        style = textStyle,
                    )
                }
                is MarkdownBlock.Paragraph -> {
                    Text(
                        text = buildInlineMarkdownAnnotatedString(block.text, onOpenPage, onCitationClick),
                        style = MaterialTheme.typography.bodyLarge,
                    )
                }
                is MarkdownBlock.BulletItem -> {
                    Row(
                        modifier = Modifier.padding(start = (block.depth * 16).dp),
                        verticalAlignment = Alignment.Top,
                    ) {
                        Text("•", style = MaterialTheme.typography.bodyLarge, modifier = Modifier.width(18.dp))
                        Text(
                            text = buildInlineMarkdownAnnotatedString(block.text, onOpenPage, onCitationClick),
                            style = MaterialTheme.typography.bodyLarge,
                        )
                    }
                }
                is MarkdownBlock.NumberedItem -> {
                    Row(
                        modifier = Modifier.padding(start = (block.depth * 18).dp),
                        verticalAlignment = Alignment.Top,
                    ) {
                        Text(
                            "${block.displayNumber}.",
                            style = MaterialTheme.typography.bodyLarge,
                            modifier = Modifier.width(24.dp),
                        )
                        Text(
                            text = buildInlineMarkdownAnnotatedString(block.text, onOpenPage, onCitationClick),
                            style = MaterialTheme.typography.bodyLarge,
                        )
                    }
                }
                is MarkdownBlock.TodoItem -> {
                    Row(
                        modifier = Modifier.padding(start = (block.depth * 16).dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Checkbox(checked = block.checked, onCheckedChange = null, modifier = Modifier.size(24.dp))
                        Spacer(Modifier.width(8.dp))
                        Text(
                            text = buildInlineMarkdownAnnotatedString(block.text, onOpenPage, onCitationClick),
                            style = MaterialTheme.typography.bodyLarge.copy(
                                textDecoration = if (block.checked) TextDecoration.LineThrough else TextDecoration.None,
                            ),
                        )
                    }
                }
                is MarkdownBlock.Quote -> {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(vertical = 2.dp),
                    ) {
                        Box(
                            modifier = Modifier
                                .width(3.dp)
                                .height(22.dp)
                                .background(MaterialTheme.colorScheme.outline)
                        )
                        Spacer(Modifier.width(10.dp))
                        Text(
                            text = buildInlineMarkdownAnnotatedString(block.text, onOpenPage, onCitationClick),
                            style = MaterialTheme.typography.bodyLarge,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
                is MarkdownBlock.Callout -> {
                    val style = calloutVisualStyle(block.type)
                    Surface(
                        color = style.containerColor,
                        shape = RoundedCornerShape(8.dp),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Row(
                            modifier = Modifier.padding(12.dp),
                            verticalAlignment = Alignment.Top,
                        ) {
                            Icon(
                                imageVector = style.icon,
                                contentDescription = block.type.label,
                                tint = style.accentColor,
                                modifier = Modifier.size(20.dp),
                            )
                            Spacer(Modifier.width(10.dp))
                            Text(
                                text = buildInlineMarkdownAnnotatedString(block.text, onOpenPage, onCitationClick),
                                style = MaterialTheme.typography.bodyMedium,
                            )
                        }
                    }
                }
                is MarkdownBlock.Code -> {
                    Surface(
                        color = MaterialTheme.colorScheme.surfaceVariant,
                        shape = RoundedCornerShape(8.dp),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Column(modifier = Modifier.padding(12.dp)) {
                            if (block.language.isNotBlank()) {
                                Text(
                                    text = block.language,
                                    style = MaterialTheme.typography.labelMedium,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                                Spacer(Modifier.height(4.dp))
                            }
                            Text(
                                text = block.code,
                                style = MaterialTheme.typography.bodyMedium.copy(fontFamily = FontFamily.Monospace),
                            )
                        }
                    }
                }
                is MarkdownBlock.Divider -> HorizontalDivider(modifier = Modifier.padding(vertical = 4.dp))
                is MarkdownBlock.Image -> {
                    val hostLabel = try {
                        URI(block.url.trim()).host?.takeIf { it.isNotBlank() } ?: block.url.trim()
                    } catch (_: Exception) {
                        block.url.trim()
                    }
                    SubcomposeAsyncImage(
                        model = block.url,
                        contentDescription = block.alt,
                        modifier = Modifier.fillMaxWidth(),
                        error = {
                            Surface(
                                color = MaterialTheme.colorScheme.surfaceVariant,
                                shape = RoundedCornerShape(8.dp),
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .border(1.dp, MaterialTheme.colorScheme.outline, RoundedCornerShape(8.dp)),
                            ) {
                                Row(
                                    modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                                ) {
                                    Icon(
                                        Icons.Outlined.BrokenImage,
                                        contentDescription = "Image failed to load",
                                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                        modifier = Modifier.size(20.dp),
                                    )
                                    Column(modifier = Modifier.weight(1f)) {
                                        Text(
                                            text = block.alt.ifBlank { "Image unavailable" },
                                            style = MaterialTheme.typography.bodyMedium,
                                            fontWeight = FontWeight.Medium,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis,
                                        )
                                        if (hostLabel.isNotBlank()) {
                                            Text(
                                                text = hostLabel,
                                                style = MaterialTheme.typography.labelMedium,
                                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                                maxLines = 1,
                                                overflow = TextOverflow.Ellipsis,
                                            )
                                        }
                                    }
                                }
                            }
                        },
                        success = {
                            val imageScope = this
                            Column(modifier = Modifier.fillMaxWidth()) {
                                imageScope.SubcomposeAsyncImageContent(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clip(RoundedCornerShape(8.dp))
                                        .border(1.dp, MaterialTheme.colorScheme.outline, RoundedCornerShape(8.dp)),
                                )
                                if (block.alt.isNotBlank()) {
                                    Text(
                                        text = block.alt,
                                        style = MaterialTheme.typography.labelMedium,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                        modifier = Modifier.padding(top = 4.dp),
                                    )
                                }
                            }
                        },
                    )
                }
                is MarkdownBlock.Table -> {
                    Surface(
                        color = MaterialTheme.colorScheme.surfaceVariant,
                        shape = RoundedCornerShape(8.dp),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Text(
                            text = block.rawMarkdown,
                            style = MaterialTheme.typography.bodyMedium.copy(fontFamily = FontFamily.Monospace),
                            modifier = Modifier.padding(10.dp),
                        )
                    }
                }
            }
        }
    }
}

data class CalloutVisualStyle(
    val icon: ImageVector,
    val accentColor: Color,
    val containerColor: Color,
)

@Composable
fun calloutVisualStyle(type: CalloutType): CalloutVisualStyle {
    val isDark = MaterialTheme.colorScheme.background.red < 0.3f
    return when (type) {
        CalloutType.NOTE -> CalloutVisualStyle(
            icon = Icons.Outlined.Info,
            accentColor = MaterialTheme.colorScheme.primary,
            containerColor = if (isDark) Color(0xFF1A2842) else Color(0xFFEEF4FF),
        )
        CalloutType.TIP -> CalloutVisualStyle(
            icon = Icons.Outlined.Lightbulb,
            accentColor = if (isDark) Color(0xFF66BB6A) else Color(0xFF2E7D32),
            containerColor = if (isDark) Color(0xFF1B2E1E) else Color(0xFFEDF7EE),
        )
        CalloutType.IMPORTANT -> CalloutVisualStyle(
            icon = Icons.Outlined.PriorityHigh,
            accentColor = if (isDark) Color(0xFFB388FF) else Color(0xFF6A1B9A),
            containerColor = if (isDark) Color(0xFF2B1F3A) else Color(0xFFF4ECFB),
        )
        CalloutType.WARNING -> CalloutVisualStyle(
            icon = Icons.Outlined.WarningAmber,
            accentColor = if (isDark) Color(0xFFFFB74D) else Color(0xFFB35F00),
            containerColor = if (isDark) Color(0xFF332714) else Color(0xFFFFF5E5),
        )
        CalloutType.CAUTION -> CalloutVisualStyle(
            icon = Icons.Outlined.ErrorOutline,
            accentColor = MaterialTheme.colorScheme.error,
            containerColor = if (isDark) Color(0xFF381C1C) else Color(0xFFFDECEC),
        )
    }
}

@Composable
fun ConflictBadge(
    modifier: Modifier = Modifier,
    onClick: (() -> Unit)? = null,
) {
    val isDark = MaterialTheme.colorScheme.background.red < 0.3f
    val fg = if (isDark) com.openvibes.notessync.ui.theme.NotionColors.ConflictBadgeDark else com.openvibes.notessync.ui.theme.NotionColors.ConflictBadgeLight
    val bg = if (isDark) com.openvibes.notessync.ui.theme.NotionColors.ConflictContainerDark else com.openvibes.notessync.ui.theme.NotionColors.ConflictContainerLight

    Surface(
        color = bg,
        shape = RoundedCornerShape(6.dp),
        modifier = if (onClick != null) modifier.clickable(onClick = onClick) else modifier,
    ) {
        Text(
            text = "Conflict",
            style = MaterialTheme.typography.labelMedium,
            color = fg,
            modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
        )
    }
}
