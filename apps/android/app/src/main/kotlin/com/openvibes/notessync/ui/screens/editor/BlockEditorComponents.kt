package com.openvibes.notessync.ui.screens.editor

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.FormatIndentDecrease
import androidx.compose.material.icons.automirrored.outlined.FormatIndentIncrease
import androidx.compose.material.icons.outlined.AutoAwesome
import androidx.compose.material.icons.outlined.BrokenImage
import androidx.compose.material.icons.outlined.CheckBox
import androidx.compose.material.icons.outlined.Code
import androidx.compose.material.icons.outlined.DeleteOutline
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.FormatBold
import androidx.compose.material.icons.outlined.FormatItalic
import androidx.compose.material.icons.outlined.FormatStrikethrough
import androidx.compose.material.icons.outlined.KeyboardHide
import androidx.compose.material.icons.outlined.Link
import androidx.compose.material.icons.outlined.TableChart
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import coil.compose.SubcomposeAsyncImage
import coil.compose.SubcomposeAsyncImageContent
import java.net.URI
import com.openvibes.notessync.data.local.PageEntity
import com.openvibes.notessync.markdown.BlockTargetType
import com.openvibes.notessync.markdown.CalloutType
import com.openvibes.notessync.markdown.MarkdownBlock
import com.openvibes.notessync.markdown.editableText
import com.openvibes.notessync.ui.components.PagePickerDialog
import com.openvibes.notessync.ui.components.buildInlineMarkdownAnnotatedString
import com.openvibes.notessync.ui.components.calloutVisualStyle

@Composable
fun BlockRow(
    block: MarkdownBlock,
    isFocused: Boolean,
    keepMountedForHandoff: Boolean,
    selection: TextRange,
    composition: TextRange?,
    onFocusBlock: () -> Unit,
    onFocusConfirmed: () -> Unit,
    onValueChange: (TextFieldValue) -> Unit,
    onEnterPressed: () -> Unit,
    onBackspaceAtStart: () -> Boolean,
    onToggleTodo: () -> Unit,
    onOpenPage: (String) -> Unit,
    onUpdateCodeLanguage: (String) -> Unit,
    onUpdateCalloutType: (CalloutType) -> Unit,
    onEditImage: (alt: String, url: String) -> Unit,
    onDeleteBlock: () -> Unit,
) {
    when (block) {
        is MarkdownBlock.Divider -> {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clickable(onClick = onFocusBlock)
                    .padding(vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                HorizontalDivider(modifier = Modifier.weight(1f))
                if (isFocused) {
                    IconButton(onClick = onDeleteBlock, modifier = Modifier.size(24.dp)) {
                        Icon(
                            Icons.Outlined.DeleteOutline,
                            contentDescription = "Remove divider",
                            modifier = Modifier.size(16.dp),
                        )
                    }
                }
            }
        }

        is MarkdownBlock.Image -> {
            var showEditDialog by remember(block.id) { mutableStateOf(false) }
            val hostLabel = remember(block.url) { extractUrlHost(block.url) }

            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(vertical = 6.dp),
            ) {
                if (block.url.isBlank()) {
                    CompactBrokenImageCard(
                        alt = block.alt,
                        host = "No URL",
                        onEdit = { showEditDialog = true },
                        onDelete = onDeleteBlock,
                    )
                } else {
                    SubcomposeAsyncImage(
                        model = block.url,
                        contentDescription = block.alt,
                        modifier = Modifier.fillMaxWidth(),
                        loading = {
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
                                    CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
                                    Text(
                                        text = block.alt.ifBlank { hostLabel },
                                        style = MaterialTheme.typography.bodyMedium,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                        modifier = Modifier.weight(1f),
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                    IconButton(onClick = { showEditDialog = true }, modifier = Modifier.size(28.dp)) {
                                        Icon(Icons.Outlined.Edit, contentDescription = "Edit image", modifier = Modifier.size(16.dp))
                                    }
                                    IconButton(onClick = onDeleteBlock, modifier = Modifier.size(28.dp)) {
                                        Icon(Icons.Outlined.DeleteOutline, contentDescription = "Remove image", modifier = Modifier.size(16.dp))
                                    }
                                }
                            }
                        },
                        error = {
                            CompactBrokenImageCard(
                                alt = block.alt,
                                host = hostLabel,
                                onEdit = { showEditDialog = true },
                                onDelete = onDeleteBlock,
                            )
                        },
                        success = {
                            val imageScope = this
                            Column(modifier = Modifier.fillMaxWidth()) {
                                Box {
                                    imageScope.SubcomposeAsyncImageContent(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .heightIn(max = 320.dp)
                                            .clip(RoundedCornerShape(8.dp))
                                            .border(1.dp, MaterialTheme.colorScheme.outline, RoundedCornerShape(8.dp))
                                            .clickable { showEditDialog = true },
                                    )
                                    Surface(
                                        color = MaterialTheme.colorScheme.surface.copy(alpha = 0.85f),
                                        shape = RoundedCornerShape(6.dp),
                                        modifier = Modifier
                                            .align(Alignment.TopEnd)
                                            .padding(8.dp),
                                    ) {
                                        Row {
                                            IconButton(onClick = { showEditDialog = true }, modifier = Modifier.size(32.dp)) {
                                                Icon(Icons.Outlined.Edit, contentDescription = "Edit image", modifier = Modifier.size(16.dp))
                                            }
                                            IconButton(onClick = onDeleteBlock, modifier = Modifier.size(32.dp)) {
                                                Icon(Icons.Outlined.DeleteOutline, contentDescription = "Remove image", modifier = Modifier.size(16.dp))
                                            }
                                        }
                                    }
                                }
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
            }
            if (showEditDialog) {
                ImageEditDialog(
                    initialAlt = block.alt,
                    initialUrl = block.url,
                    onSave = { alt, url ->
                        onEditImage(alt, url)
                        showEditDialog = false
                    },
                    onDismiss = { showEditDialog = false },
                )
            }
        }

        is MarkdownBlock.Code -> {
            var showLangDialog by remember(block.id) { mutableStateOf(false) }
            Surface(
                color = MaterialTheme.colorScheme.surfaceVariant,
                shape = RoundedCornerShape(10.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(vertical = 4.dp),
            ) {
                Column(modifier = Modifier.padding(12.dp)) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Surface(
                            onClick = { showLangDialog = true },
                            color = MaterialTheme.colorScheme.surface,
                            shape = RoundedCornerShape(6.dp),
                        ) {
                            Text(
                                text = block.language.ifBlank { "plain text" },
                                style = MaterialTheme.typography.labelMedium,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp),
                            )
                        }
                        if (isFocused) {
                            IconButton(onClick = onDeleteBlock, modifier = Modifier.size(24.dp)) {
                                Icon(
                                    Icons.Outlined.DeleteOutline,
                                    contentDescription = "Delete code block",
                                    modifier = Modifier.size(16.dp),
                                )
                            }
                        }
                    }
                    Spacer(Modifier.height(6.dp))
                    EditableBlockField(
                        blockId = block.id,
                        text = block.code,
                        placeholder = "Write code…",
                        textStyle = MaterialTheme.typography.bodyMedium.copy(
                            fontFamily = FontFamily.Monospace,
                            color = MaterialTheme.colorScheme.onSurface,
                        ),
                        isFocused = isFocused,
                        keepMountedForHandoff = keepMountedForHandoff,
                        renderInlineWhenUnfocused = false,
                        allowRawEnter = true,
                        selection = selection,
                        composition = composition,
                        onFocusBlock = onFocusBlock,
                        onFocusConfirmed = onFocusConfirmed,
                        onValueChange = onValueChange,
                        onEnterPressed = onEnterPressed,
                        onBackspaceAtStart = onBackspaceAtStart,
                        onOpenPage = onOpenPage,
                    )
                }
            }
            if (showLangDialog) {
                var lang by remember { mutableStateOf(block.language) }
                AlertDialog(
                    onDismissRequest = { showLangDialog = false },
                    title = { Text("Code language") },
                    text = {
                        OutlinedTextField(
                            value = lang,
                            onValueChange = { lang = it },
                            placeholder = { Text("e.g. python, kotlin, json") },
                            singleLine = true,
                            modifier = Modifier.fillMaxWidth(),
                        )
                    },
                    confirmButton = {
                        TextButton(
                            onClick = {
                                onUpdateCodeLanguage(lang)
                                showLangDialog = false
                            }
                        ) { Text("Apply") }
                    },
                    dismissButton = {
                        TextButton(onClick = { showLangDialog = false }) { Text("Cancel") }
                    },
                )
            }
        }

        is MarkdownBlock.Table -> {
            Surface(
                color = MaterialTheme.colorScheme.surfaceVariant,
                shape = RoundedCornerShape(8.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(vertical = 4.dp),
            ) {
                Column(modifier = Modifier.padding(10.dp)) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Icon(
                            Icons.Outlined.TableChart,
                            contentDescription = null,
                            modifier = Modifier.size(15.dp),
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        Text(
                            "Table (Markdown)",
                            style = MaterialTheme.typography.labelMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Spacer(Modifier.height(4.dp))
                    EditableBlockField(
                        blockId = block.id,
                        text = block.rawMarkdown,
                        placeholder = "| Col 1 | Col 2 |",
                        textStyle = MaterialTheme.typography.bodyMedium.copy(
                            fontFamily = FontFamily.Monospace,
                            color = MaterialTheme.colorScheme.onSurface,
                        ),
                        isFocused = isFocused,
                        keepMountedForHandoff = keepMountedForHandoff,
                        renderInlineWhenUnfocused = false,
                        allowRawEnter = true,
                        selection = selection,
                        composition = composition,
                        onFocusBlock = onFocusBlock,
                        onFocusConfirmed = onFocusConfirmed,
                        onValueChange = onValueChange,
                        onEnterPressed = onEnterPressed,
                        onBackspaceAtStart = onBackspaceAtStart,
                        onOpenPage = onOpenPage,
                    )
                }
            }
        }

        is MarkdownBlock.Callout -> {
            val style = calloutVisualStyle(block.type)
            var typeMenuExpanded by remember { mutableStateOf(false) }
            Surface(
                color = style.containerColor,
                shape = RoundedCornerShape(10.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(vertical = 4.dp),
            ) {
                Row(
                    modifier = Modifier.padding(12.dp),
                    verticalAlignment = Alignment.Top,
                ) {
                    Box {
                        IconButton(
                            onClick = { typeMenuExpanded = true },
                            modifier = Modifier.size(24.dp),
                        ) {
                            Icon(
                                imageVector = style.icon,
                                contentDescription = block.type.label,
                                tint = style.accentColor,
                                modifier = Modifier.size(20.dp),
                            )
                        }
                        DropdownMenu(
                            expanded = typeMenuExpanded,
                            onDismissRequest = { typeMenuExpanded = false },
                        ) {
                            CalloutType.entries.forEach { entry ->
                                DropdownMenuItem(
                                    text = { Text(entry.label) },
                                    onClick = {
                                        typeMenuExpanded = false
                                        onUpdateCalloutType(entry)
                                    },
                                )
                            }
                        }
                    }
                    Spacer(Modifier.width(10.dp))
                    EditableBlockField(
                        blockId = block.id,
                        text = block.text,
                        placeholder = "${block.type.label}…",
                        textStyle = MaterialTheme.typography.bodyLarge.copy(
                            color = MaterialTheme.colorScheme.onSurface,
                        ),
                        isFocused = isFocused,
                        keepMountedForHandoff = keepMountedForHandoff,
                        renderInlineWhenUnfocused = true,
                        allowRawEnter = false,
                        selection = selection,
                        composition = composition,
                        onFocusBlock = onFocusBlock,
                        onFocusConfirmed = onFocusConfirmed,
                        onValueChange = onValueChange,
                        onEnterPressed = onEnterPressed,
                        onBackspaceAtStart = onBackspaceAtStart,
                        onOpenPage = onOpenPage,
                        modifier = Modifier.weight(1f),
                    )
                }
            }
        }

        is MarkdownBlock.Quote -> {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(vertical = 4.dp),
            ) {
                Box(
                    modifier = Modifier
                        .width(3.dp)
                        .height(26.dp)
                        .background(MaterialTheme.colorScheme.primary.copy(alpha = 0.65f))
                )
                Spacer(Modifier.width(12.dp))
                EditableBlockField(
                    blockId = block.id,
                    text = block.text,
                    placeholder = "Quote…",
                    textStyle = MaterialTheme.typography.bodyLarge.copy(
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    ),
                    isFocused = isFocused,
                    keepMountedForHandoff = keepMountedForHandoff,
                    renderInlineWhenUnfocused = true,
                    allowRawEnter = false,
                    selection = selection,
                    composition = composition,
                    onFocusBlock = onFocusBlock,
                    onFocusConfirmed = onFocusConfirmed,
                    onValueChange = onValueChange,
                    onEnterPressed = onEnterPressed,
                    onBackspaceAtStart = onBackspaceAtStart,
                    onOpenPage = onOpenPage,
                    modifier = Modifier.weight(1f),
                )
            }
        }

        is MarkdownBlock.BulletItem -> {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(start = (block.depth * 20).dp, top = 2.dp, bottom = 2.dp),
                verticalAlignment = Alignment.Top,
            ) {
                Text(
                    text = "•",
                    style = MaterialTheme.typography.bodyLarge,
                    fontWeight = FontWeight.Bold,
                    modifier = Modifier.width(20.dp),
                )
                EditableBlockField(
                    blockId = block.id,
                    text = block.text,
                    placeholder = "List item",
                    textStyle = MaterialTheme.typography.bodyLarge.copy(
                        color = MaterialTheme.colorScheme.onSurface,
                    ),
                    isFocused = isFocused,
                    keepMountedForHandoff = keepMountedForHandoff,
                    renderInlineWhenUnfocused = true,
                    allowRawEnter = false,
                    selection = selection,
                    composition = composition,
                    onFocusBlock = onFocusBlock,
                    onFocusConfirmed = onFocusConfirmed,
                    onValueChange = onValueChange,
                    onEnterPressed = onEnterPressed,
                    onBackspaceAtStart = onBackspaceAtStart,
                    onOpenPage = onOpenPage,
                    modifier = Modifier.weight(1f),
                )
            }
        }

        is MarkdownBlock.NumberedItem -> {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(start = (block.depth * 22).dp, top = 2.dp, bottom = 2.dp),
                verticalAlignment = Alignment.Top,
            ) {
                Text(
                    text = "${block.displayNumber}.",
                    style = MaterialTheme.typography.bodyLarge,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.width(26.dp),
                )
                EditableBlockField(
                    blockId = block.id,
                    text = block.text,
                    placeholder = "List item",
                    textStyle = MaterialTheme.typography.bodyLarge.copy(
                        color = MaterialTheme.colorScheme.onSurface,
                    ),
                    isFocused = isFocused,
                    keepMountedForHandoff = keepMountedForHandoff,
                    renderInlineWhenUnfocused = true,
                    allowRawEnter = false,
                    selection = selection,
                    composition = composition,
                    onFocusBlock = onFocusBlock,
                    onFocusConfirmed = onFocusConfirmed,
                    onValueChange = onValueChange,
                    onEnterPressed = onEnterPressed,
                    onBackspaceAtStart = onBackspaceAtStart,
                    onOpenPage = onOpenPage,
                    modifier = Modifier.weight(1f),
                )
            }
        }

        is MarkdownBlock.TodoItem -> {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(start = (block.depth * 20).dp, top = 1.dp, bottom = 1.dp),
                verticalAlignment = Alignment.Top,
            ) {
                Checkbox(
                    checked = block.checked,
                    onCheckedChange = { onToggleTodo() },
                    modifier = Modifier.size(24.dp),
                )
                Spacer(Modifier.width(8.dp))
                EditableBlockField(
                    blockId = block.id,
                    text = block.text,
                    placeholder = "To-do",
                    textStyle = MaterialTheme.typography.bodyLarge.copy(
                        color = if (block.checked) {
                            MaterialTheme.colorScheme.onSurfaceVariant
                        } else {
                            MaterialTheme.colorScheme.onSurface
                        },
                        textDecoration = if (block.checked) TextDecoration.LineThrough else TextDecoration.None,
                    ),
                    isFocused = isFocused,
                    keepMountedForHandoff = keepMountedForHandoff,
                    renderInlineWhenUnfocused = true,
                    allowRawEnter = false,
                    selection = selection,
                    composition = composition,
                    onFocusBlock = onFocusBlock,
                    onFocusConfirmed = onFocusConfirmed,
                    onValueChange = onValueChange,
                    onEnterPressed = onEnterPressed,
                    onBackspaceAtStart = onBackspaceAtStart,
                    onOpenPage = onOpenPage,
                    modifier = Modifier
                        .weight(1f)
                        .padding(top = 1.dp),
                )
            }
        }

        is MarkdownBlock.Heading -> {
            val style = when (block.level) {
                1 -> MaterialTheme.typography.headlineMedium
                2 -> MaterialTheme.typography.headlineSmall
                else -> MaterialTheme.typography.titleLarge
            }.copy(color = MaterialTheme.colorScheme.onSurface)

            EditableBlockField(
                blockId = block.id,
                text = block.text,
                placeholder = "Heading ${block.level}",
                textStyle = style,
                isFocused = isFocused,
                keepMountedForHandoff = keepMountedForHandoff,
                renderInlineWhenUnfocused = true,
                allowRawEnter = false,
                selection = selection,
                composition = composition,
                onFocusBlock = onFocusBlock,
                onFocusConfirmed = onFocusConfirmed,
                onValueChange = onValueChange,
                onEnterPressed = onEnterPressed,
                onBackspaceAtStart = onBackspaceAtStart,
                onOpenPage = onOpenPage,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(top = 8.dp, bottom = 2.dp),
            )
        }

        is MarkdownBlock.Paragraph -> {
            EditableBlockField(
                blockId = block.id,
                text = block.text,
                placeholder = if (isFocused) "Type '/' for commands" else "",
                textStyle = MaterialTheme.typography.bodyLarge.copy(
                    color = MaterialTheme.colorScheme.onSurface,
                ),
                isFocused = isFocused,
                keepMountedForHandoff = keepMountedForHandoff,
                renderInlineWhenUnfocused = true,
                allowRawEnter = false,
                selection = selection,
                composition = composition,
                onFocusBlock = onFocusBlock,
                onFocusConfirmed = onFocusConfirmed,
                onValueChange = onValueChange,
                onEnterPressed = onEnterPressed,
                onBackspaceAtStart = onBackspaceAtStart,
                onOpenPage = onOpenPage,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(vertical = 3.dp),
            )
        }
    }
}

@Composable
private fun CompactBrokenImageCard(
    alt: String,
    host: String,
    onEdit: () -> Unit,
    onDelete: () -> Unit,
) {
    Surface(
        color = MaterialTheme.colorScheme.surfaceVariant,
        shape = RoundedCornerShape(8.dp),
        modifier = Modifier
            .fillMaxWidth()
            .border(1.dp, MaterialTheme.colorScheme.outline, RoundedCornerShape(8.dp))
            .clickable(onClick = onEdit),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Icon(
                imageVector = Icons.Outlined.BrokenImage,
                contentDescription = "Image failed to load",
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.size(20.dp),
            )
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = alt.ifBlank { "Image unavailable" },
                    style = MaterialTheme.typography.bodyMedium,
                    fontWeight = FontWeight.Medium,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    text = host,
                    style = MaterialTheme.typography.labelMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            IconButton(onClick = onEdit, modifier = Modifier.size(30.dp)) {
                Icon(Icons.Outlined.Edit, contentDescription = "Edit image", modifier = Modifier.size(16.dp))
            }
            IconButton(onClick = onDelete, modifier = Modifier.size(30.dp)) {
                Icon(Icons.Outlined.DeleteOutline, contentDescription = "Remove image", modifier = Modifier.size(16.dp))
            }
        }
    }
}

private fun extractUrlHost(rawUrl: String): String {
    val trimmed = rawUrl.trim()
    if (trimmed.isEmpty()) return "No URL"
    return try {
        URI(trimmed).host?.takeIf { it.isNotBlank() } ?: trimmed
    } catch (_: Exception) {
        trimmed
    }
}

@Composable
private fun EditableBlockField(
    blockId: String,
    text: String,
    placeholder: String,
    textStyle: TextStyle,
    isFocused: Boolean,
    keepMountedForHandoff: Boolean,
    renderInlineWhenUnfocused: Boolean,
    allowRawEnter: Boolean,
    selection: TextRange,
    composition: TextRange?,
    onFocusBlock: () -> Unit,
    onFocusConfirmed: () -> Unit,
    onValueChange: (TextFieldValue) -> Unit,
    onEnterPressed: () -> Unit,
    onBackspaceAtStart: () -> Boolean,
    onOpenPage: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    if (!isFocused && !keepMountedForHandoff && renderInlineWhenUnfocused) {
        Box(
            modifier = modifier
                .fillMaxWidth()
                .clickable(onClick = onFocusBlock),
        ) {
            if (text.isEmpty()) {
                Text(
                    text = placeholder,
                    style = textStyle,
                    color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.55f),
                )
            } else {
                Text(
                    text = buildInlineMarkdownAnnotatedString(text, onOpenPage),
                    style = textStyle,
                )
            }
        }
        return
    }

    val focusRequester = remember(blockId) { FocusRequester() }
    var focusRequested by remember(blockId) { mutableStateOf(false) }

    SideEffect {
        if (!isFocused) {
            focusRequested = false
        }
    }

    LaunchedEffect(isFocused) {
        if (isFocused && !focusRequested) {
            focusRequested = true
            try {
                focusRequester.requestFocus()
            } catch (_: Exception) {
            }
        }
    }

    val safeStart = selection.start.coerceIn(0, text.length)
    val safeEnd = selection.end.coerceIn(0, text.length)
    val tfv = TextFieldValue(
        text = text,
        selection = TextRange(safeStart, safeEnd),
        composition = composition?.takeIf {
            it.start >= 0 && it.end <= text.length && it.start <= it.end
        },
    )

    BasicTextField(
        value = tfv,
        onValueChange = onValueChange,
        textStyle = textStyle,
        cursorBrush = SolidColor(MaterialTheme.colorScheme.primary),
        modifier = modifier
            .fillMaxWidth()
            .focusRequester(focusRequester)
            .onGloballyPositioned {
                if (isFocused && !focusRequested) {
                    focusRequested = true
                    try {
                        focusRequester.requestFocus()
                    } catch (_: Exception) {
                    }
                }
            }
            .onFocusChanged { focusState ->
                if (focusState.isFocused) {
                    if (isFocused) {
                        onFocusConfirmed()
                    } else if (!keepMountedForHandoff) {
                        onFocusBlock()
                    }
                }
            }
            .onPreviewKeyEvent { event ->
                if (event.type == KeyEventType.KeyDown) {
                    when (event.key) {
                        Key.Backspace -> {
                            if (tfv.selection.collapsed && tfv.selection.start == 0) {
                                return@onPreviewKeyEvent onBackspaceAtStart()
                            }
                        }
                        Key.Enter -> {
                            if (!allowRawEnter && !event.isShiftPressed) {
                                onEnterPressed()
                                return@onPreviewKeyEvent true
                            }
                        }
                    }
                }
                false
            },
        decorationBox = { innerTextField ->
            Box(modifier = Modifier.fillMaxWidth()) {
                if (text.isEmpty() && placeholder.isNotEmpty()) {
                    Text(
                        text = placeholder,
                        style = textStyle,
                        color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.55f),
                    )
                }
                innerTextField()
            }
        },
    )
}

@Composable
fun SlashCommandMenu(
    query: String,
    onSelectBlockType: (BlockTargetType) -> Unit,
    onSelectAi: () -> Unit,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val matches = remember(query) {
        val q = query.trim().lowercase()
        BlockTargetType.entries.filter {
            q.isEmpty() ||
                it.title.lowercase().contains(q) ||
                it.shortcut.lowercase().contains(q) ||
                it.name.lowercase().contains(q)
        }
    }
    val showAi = query.isBlank() || "ai".contains(query, ignoreCase = true) || "ask".contains(query, ignoreCase = true)

    Surface(
        tonalElevation = 4.dp,
        shadowElevation = 6.dp,
        shape = RoundedCornerShape(12.dp),
        color = MaterialTheme.colorScheme.surface,
        modifier = modifier
            .fillMaxWidth()
            .border(1.dp, MaterialTheme.colorScheme.outline, RoundedCornerShape(12.dp)),
    ) {
        LazyColumn(
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(max = 240.dp)
                .padding(vertical = 4.dp),
        ) {
            if (showAi) {
                item(key = "slash-ai") {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable(onClick = onSelectAi)
                            .padding(horizontal = 14.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icon(
                            Icons.Outlined.AutoAwesome,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.primary,
                            modifier = Modifier.size(18.dp),
                        )
                        Spacer(Modifier.width(12.dp))
                        Column(modifier = Modifier.weight(1f)) {
                            Text("AI Assistant", style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium)
                            Text("Summarize, rewrite, or continue", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
            }
            items(matches, key = { it.name }) { target ->
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable { onSelectBlockType(target) }
                        .padding(horizontal = 14.dp, vertical = 9.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Surface(
                        color = MaterialTheme.colorScheme.surfaceVariant,
                        shape = RoundedCornerShape(6.dp),
                        modifier = Modifier.width(44.dp),
                    ) {
                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier.padding(vertical = 4.dp),
                        ) {
                            Text(
                                text = target.shortcut,
                                style = MaterialTheme.typography.labelMedium,
                                fontFamily = FontFamily.Monospace,
                            )
                        }
                    }
                    Spacer(Modifier.width(12.dp))
                    Column(modifier = Modifier.weight(1f)) {
                        Text(target.title, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium)
                        Text(target.subtitle, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
            if (matches.isEmpty() && !showAi) {
                item {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable(onClick = onDismiss)
                            .padding(14.dp),
                    ) {
                        Text(
                            "No matching block types",
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }
        }
    }
}

@Composable
fun FormattingToolbar(
    onBold: () -> Unit,
    onItalic: () -> Unit,
    onCode: () -> Unit,
    onStrike: () -> Unit,
    onLink: () -> Unit,
    onIndent: () -> Unit,
    onOutdent: () -> Unit,
    onCheckbox: () -> Unit,
    onSlash: () -> Unit,
    onAi: () -> Unit,
    onDismissKeyboard: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Surface(
        tonalElevation = 2.dp,
        color = MaterialTheme.colorScheme.surfaceContainer,
        modifier = modifier.fillMaxWidth(),
    ) {
        Column {
            HorizontalDivider()
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState())
                    .padding(horizontal = 6.dp, vertical = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                TextButton(onClick = onSlash) { Text("/") }
                IconButton(onClick = onBold) { Icon(Icons.Outlined.FormatBold, contentDescription = "Bold") }
                IconButton(onClick = onItalic) { Icon(Icons.Outlined.FormatItalic, contentDescription = "Italic") }
                IconButton(onClick = onCode) { Icon(Icons.Outlined.Code, contentDescription = "Inline code") }
                IconButton(onClick = onStrike) { Icon(Icons.Outlined.FormatStrikethrough, contentDescription = "Strikethrough") }
                IconButton(onClick = onLink) { Icon(Icons.Outlined.Link, contentDescription = "Insert link") }
                IconButton(onClick = onCheckbox) { Icon(Icons.Outlined.CheckBox, contentDescription = "To-do checkbox") }
                IconButton(onClick = onIndent) {
                    Icon(Icons.AutoMirrored.Outlined.FormatIndentIncrease, contentDescription = "Indent")
                }
                IconButton(onClick = onOutdent) {
                    Icon(Icons.AutoMirrored.Outlined.FormatIndentDecrease, contentDescription = "Outdent")
                }
                IconButton(onClick = onAi) {
                    Icon(
                        Icons.Outlined.AutoAwesome,
                        contentDescription = "AI transform",
                        tint = MaterialTheme.colorScheme.primary,
                    )
                }
                IconButton(onClick = onDismissKeyboard) {
                    Icon(Icons.Outlined.KeyboardHide, contentDescription = "Done editing")
                }
            }
        }
    }
}

@Composable
fun LinkInsertDialog(
    activePages: List<PageEntity>,
    onInsert: (label: String, url: String) -> Unit,
    onDismiss: () -> Unit,
) {
    var label by remember { mutableStateOf("") }
    var url by remember { mutableStateOf("https://") }
    var showPagePicker by remember { mutableStateOf(false) }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Insert link") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                OutlinedTextField(
                    value = label,
                    onValueChange = { label = it },
                    label = { Text("Display text") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = url,
                    onValueChange = { url = it },
                    label = { Text("URL or page://id") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedButton(
                    onClick = { showPagePicker = true },
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text("Link to an existing page")
                }
            }
        },
        confirmButton = {
            TextButton(
                enabled = url.isNotBlank(),
                onClick = {
                    onInsert(label.trim(), url.trim())
                    onDismiss()
                },
            ) {
                Text("Insert")
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text("Cancel") }
        },
    )

    if (showPagePicker) {
        PagePickerDialog(
            title = "Select target page",
            pages = activePages,
            allowRootOption = false,
            onSelect = { page ->
                if (page != null) {
                    if (label.isBlank()) label = page.title.ifBlank { "Untitled" }
                    url = "page://${page.id}"
                }
            },
            onDismiss = { showPagePicker = false },
        )
    }
}

@Composable
fun ImageEditDialog(
    initialAlt: String,
    initialUrl: String,
    onSave: (alt: String, url: String) -> Unit,
    onDismiss: () -> Unit,
) {
    var alt by remember { mutableStateOf(initialAlt) }
    var url by remember { mutableStateOf(initialUrl) }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Image URL") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                OutlinedTextField(
                    value = url,
                    onValueChange = { url = it },
                    label = { Text("Image URL") },
                    placeholder = { Text("https://example.com/image.png") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = alt,
                    onValueChange = { alt = it },
                    label = { Text("Caption / alt text") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        },
        confirmButton = {
            TextButton(
                enabled = url.isNotBlank(),
                onClick = { onSave(alt.trim(), url.trim()) },
            ) {
                Text("Save")
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text("Cancel") }
        },
    )
}
