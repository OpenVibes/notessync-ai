package com.openvibes.notessync.ui.screens.editor

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.DriveFileMove
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.AutoAwesome
import androidx.compose.material.icons.outlined.CloudOff
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material.icons.outlined.DeleteOutline
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.Menu
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material.icons.outlined.QuestionAnswer
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material.icons.outlined.Star
import androidx.compose.material.icons.outlined.StarOutline
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.openvibes.notessync.data.repository.PageTreeHelper
import com.openvibes.notessync.markdown.BlockTargetType
import com.openvibes.notessync.ui.components.ConflictBadge
import com.openvibes.notessync.ui.components.EmojiPickerSheet
import com.openvibes.notessync.ui.components.HighlightedSnippetText
import com.openvibes.notessync.ui.components.PagePickerDialog
import com.openvibes.notessync.util.TimeUtil

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun EditorScreen(
    viewModel: EditorViewModel,
    showDrawerButton: Boolean,
    onOpenDrawer: () -> Unit,
    onNavigateBack: () -> Unit,
    onOpenPage: (String) -> Unit,
    onOpenAskAiForPage: (String) -> Unit,
) {
    val state by viewModel.uiState.collectAsStateWithLifecycle()
    val focusManager = LocalFocusManager.current
    val clipboard = LocalClipboardManager.current

    var showEmojiPicker by remember { mutableStateOf(false) }
    var showOverflowMenu by remember { mutableStateOf(false) }
    var showMoveDialog by remember { mutableStateOf(false) }
    var showLinkDialog by remember { mutableStateOf(false) }
    var showImageInsertDialog by remember { mutableStateOf(false) }
    var showAiTransformSheet by remember { mutableStateOf(false) }
    var showConflictDialog by remember { mutableStateOf(false) }
    var showSyncErrorDialog by remember { mutableStateOf(false) }
    var aiSourceSnapshot by remember { mutableStateOf("" to false) }

    Scaffold(
        topBar = {
            TopAppBar(
                title = {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        if (state.breadcrumbs.isNotEmpty()) {
                            val parent = state.breadcrumbs.last()
                            Text(
                                text = "${parent.icon.orEmpty()} ${parent.title.ifBlank { "Untitled" }}".trim(),
                                style = MaterialTheme.typography.bodyMedium,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier
                                    .weight(1f, fill = false)
                                    .clickable { onOpenPage(parent.id) },
                            )
                        } else {
                            Text(
                                text = state.title.ifBlank { "Untitled" },
                                style = MaterialTheme.typography.titleMedium,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f, fill = false),
                            )
                        }
                        if (state.isConflictCopy) {
                            ConflictBadge(onClick = { showConflictDialog = true })
                        }
                        if (!state.page?.syncError.isNullOrBlank()) {
                            IconButton(
                                onClick = { showSyncErrorDialog = true },
                                modifier = Modifier.size(24.dp),
                            ) {
                                Icon(
                                    Icons.Outlined.ErrorOutline,
                                    contentDescription = "Sync error",
                                    tint = MaterialTheme.colorScheme.error,
                                    modifier = Modifier.size(18.dp),
                                )
                            }
                        }
                    }
                },
                navigationIcon = {
                    if (showDrawerButton) {
                        IconButton(onClick = onOpenDrawer) {
                            Icon(Icons.Outlined.Menu, contentDescription = "Menu")
                        }
                    } else {
                        IconButton(onClick = onNavigateBack) {
                            Icon(Icons.AutoMirrored.Outlined.ArrowBack, contentDescription = "Back")
                        }
                    }
                },
                actions = {
                    val page = state.page
                    if (page != null) {
                        IconButton(onClick = viewModel::toggleFavorite) {
                            Icon(
                                imageVector = if (page.isFavorite) Icons.Outlined.Star else Icons.Outlined.StarOutline,
                                contentDescription = "Favorite",
                                tint = if (page.isFavorite) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        IconButton(
                            onClick = {
                                aiSourceSnapshot = viewModel.selectedTextOrWholePage()
                                showAiTransformSheet = true
                            }
                        ) {
                            Icon(Icons.Outlined.AutoAwesome, contentDescription = "AI transform")
                        }
                        IconButton(onClick = { onOpenAskAiForPage(page.id) }) {
                            Icon(Icons.Outlined.QuestionAnswer, contentDescription = "Ask AI about this page")
                        }
                        Box {
                            IconButton(onClick = { showOverflowMenu = true }) {
                                Icon(Icons.Outlined.MoreVert, contentDescription = "More options")
                            }
                            DropdownMenu(
                                expanded = showOverflowMenu,
                                onDismissRequest = { showOverflowMenu = false },
                            ) {
                                DropdownMenuItem(
                                    text = { Text("Add sub-page") },
                                    leadingIcon = { Icon(Icons.Outlined.Add, contentDescription = null) },
                                    onClick = {
                                        showOverflowMenu = false
                                        viewModel.createSubPage(onOpenPage)
                                    },
                                )
                                DropdownMenuItem(
                                    text = { Text("Move to…") },
                                    leadingIcon = { Icon(Icons.AutoMirrored.Outlined.DriveFileMove, contentDescription = null) },
                                    onClick = {
                                        showOverflowMenu = false
                                        showMoveDialog = true
                                    },
                                )
                                DropdownMenuItem(
                                    text = { Text("Copy Markdown") },
                                    leadingIcon = { Icon(Icons.Outlined.ContentCopy, contentDescription = null) },
                                    onClick = {
                                        showOverflowMenu = false
                                        clipboard.setText(AnnotatedString(viewModel.exportMarkdown()))
                                    },
                                )
                                DropdownMenuItem(
                                    text = { Text("Move to Trash", color = MaterialTheme.colorScheme.error) },
                                    leadingIcon = {
                                        Icon(
                                            Icons.Outlined.DeleteOutline,
                                            contentDescription = null,
                                            tint = MaterialTheme.colorScheme.error,
                                        )
                                    },
                                    onClick = {
                                        showOverflowMenu = false
                                        viewModel.moveToTrash(onNavigateBack)
                                    },
                                )
                            }
                        }
                    }
                },
            )
        },
        bottomBar = {
            if (state.focusedBlockId != null) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .navigationBarsPadding()
                        .imePadding(),
                ) {
                    val slashQuery = state.slashQuery
                    if (slashQuery != null) {
                        SlashCommandMenu(
                            query = slashQuery,
                            onSelectBlockType = { target ->
                                if (target == BlockTargetType.IMAGE) {
                                    showImageInsertDialog = true
                                } else {
                                    viewModel.convertFocusedBlock(target, clearSlashCommand = true)
                                }
                            },
                            onSelectAi = {
                                aiSourceSnapshot = viewModel.selectedTextOrWholePage()
                                showAiTransformSheet = true
                            },
                            onDismiss = {
                                val fid = state.focusedBlockId
                                if (fid != null) {
                                    viewModel.onBlockValueChange(fid, "", TextRange.Zero, null)
                                }
                            },
                            modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
                        )
                    }
                    FormattingToolbar(
                        onBold = { viewModel.wrapFocusedSelection("**") },
                        onItalic = { viewModel.wrapFocusedSelection("*") },
                        onCode = { viewModel.wrapFocusedSelection("`") },
                        onStrike = { viewModel.wrapFocusedSelection("~~") },
                        onLink = { showLinkDialog = true },
                        onIndent = viewModel::indentFocused,
                        onOutdent = viewModel::outdentFocused,
                        onCheckbox = viewModel::toggleFocusedTodoOrBullet,
                        onSlash = viewModel::triggerSlashOnFocused,
                        onAi = {
                            aiSourceSnapshot = viewModel.selectedTextOrWholePage()
                            showAiTransformSheet = true
                        },
                        onDismissKeyboard = {
                            focusManager.clearFocus()
                            viewModel.onFocusBlock(null)
                        },
                    )
                }
            }
        },
    ) { padding ->
        val page = state.page
        if (state.isLoading) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(padding),
                contentAlignment = Alignment.Center,
            ) {
                CircularProgressIndicator()
            }
            return@Scaffold
        }

        if (page == null) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(padding),
                contentAlignment = Alignment.Center,
            ) {
                Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("Page not found or deleted", style = MaterialTheme.typography.titleMedium)
                    OutlinedButton(onClick = onNavigateBack) { Text("Back") }
                }
            }
            return@Scaffold
        }

        val listState = rememberLazyListState()
        LaunchedEffect(state.focusedBlockId) {
            val fid = state.focusedBlockId ?: return@LaunchedEffect
            val blockIdx = state.blocks.indexOfFirst { it.id == fid }
            if (blockIdx >= 0) {
                val itemIndex = blockIdx + 1 // header is item 0
                val isVisible = listState.layoutInfo.visibleItemsInfo.any { it.index == itemIndex }
                if (!isVisible) {
                    listState.animateScrollToItem(itemIndex)
                }
            }
        }

        LazyColumn(
            state = listState,
            modifier = Modifier
                .fillMaxSize()
                .padding(padding),
            contentPadding = PaddingValues(horizontal = 20.dp, vertical = 14.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            // Header: Icon + Large Title + Meta
            item(key = "page-header") {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(bottom = 12.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Surface(
                            onClick = { showEmojiPicker = true },
                            color = MaterialTheme.colorScheme.surfaceVariant,
                            shape = RoundedCornerShape(8.dp),
                        ) {
                            Text(
                                text = page.icon ?: "Add icon",
                                fontSize = if (page.icon != null) 24.sp else 13.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.padding(
                                    horizontal = if (page.icon != null) 10.dp else 10.dp,
                                    vertical = 5.dp,
                                ),
                            )
                        }
                        Text(
                            text = buildString {
                                append("Updated ")
                                append(TimeUtil.formatRelativeTime(page.updatedAt))
                                if (page.dirty) append(" · Unsynced")
                            },
                            style = MaterialTheme.typography.labelMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }

                    BasicTextField(
                        value = state.title,
                        onValueChange = viewModel::onTitleChange,
                        textStyle = MaterialTheme.typography.headlineLarge.copy(
                            color = MaterialTheme.colorScheme.onSurface,
                        ),
                        cursorBrush = SolidColor(MaterialTheme.colorScheme.primary),
                        modifier = Modifier
                            .fillMaxWidth()
                            .onFocusChanged { if (it.isFocused) viewModel.onFocusBlock(null) },
                        decorationBox = { inner ->
                            Box {
                                if (state.title.isEmpty()) {
                                    Text(
                                        "Untitled",
                                        style = MaterialTheme.typography.headlineLarge,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.45f),
                                    )
                                }
                                inner()
                            }
                        },
                    )
                }
            }

            // Block list
            items(state.blocks, key = { it.id }) { block ->
                BlockRow(
                    block = block,
                    isFocused = state.focusedBlockId == block.id,
                    keepMountedForHandoff = state.focusHandoff?.fromBlockId == block.id,
                    selection = state.selections[block.id] ?: TextRange.Zero,
                    composition = state.compositions[block.id],
                    onFocusBlock = { viewModel.onFocusBlock(block.id, cursorAtEnd = true) },
                    onFocusConfirmed = { viewModel.onFocusConfirmed(block.id) },
                    onValueChange = { tfv ->
                        viewModel.onBlockValueChange(block.id, tfv.text, tfv.selection, tfv.composition)
                    },
                    onEnterPressed = { viewModel.onEnterKeyPressed(block.id) },
                    onBackspaceAtStart = { viewModel.onBackspaceAtStart(block.id) },
                    onToggleTodo = { viewModel.toggleTodo(block.id) },
                    onOpenPage = onOpenPage,
                    onUpdateCodeLanguage = { lang -> viewModel.updateCodeLanguage(block.id, lang) },
                    onUpdateCalloutType = { type -> viewModel.updateCalloutType(block.id, type) },
                    onEditImage = { alt, url -> viewModel.updateImageBlock(block.id, alt, url) },
                    onDeleteBlock = { viewModel.removeBlock(block.id) },
                )
            }

            // Tap-to-continue area below blocks
            item(key = "editor-tap-area") {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(56.dp)
                        .clickable { viewModel.appendOrFocusTrailingParagraph() },
                )
            }

            // Sub-pages section
            item(key = "subpages-section") {
                HorizontalDivider(modifier = Modifier.padding(vertical = 8.dp))
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            "Sub-pages",
                            style = MaterialTheme.typography.labelMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        TextButton(onClick = { viewModel.createSubPage(onOpenPage) }) {
                            Icon(Icons.Outlined.Add, contentDescription = null, modifier = Modifier.size(16.dp))
                            Spacer(Modifier.width(4.dp))
                            Text("Add sub-page")
                        }
                    }

                    if (state.subPages.isEmpty()) {
                        Text(
                            "No sub-pages yet.",
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    } else {
                        for (child in state.subPages) {
                            Surface(
                                color = MaterialTheme.colorScheme.surfaceContainer,
                                shape = RoundedCornerShape(8.dp),
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clickable { onOpenPage(child.id) },
                            ) {
                                Row(
                                    modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    if (!child.icon.isNullOrBlank()) {
                                        Text(child.icon)
                                    } else {
                                        Icon(
                                            Icons.Outlined.Description,
                                            contentDescription = null,
                                            modifier = Modifier.size(16.dp),
                                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                        )
                                    }
                                    Text(
                                        text = child.title.ifBlank { "Untitled" },
                                        style = MaterialTheme.typography.bodyMedium,
                                        modifier = Modifier.weight(1f),
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                }
                            }
                        }
                    }
                }
            }

            // Related pages section
            item(key = "related-section") {
                Spacer(Modifier.height(12.dp))
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            "Related pages",
                            style = MaterialTheme.typography.labelMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        IconButton(
                            onClick = viewModel::refreshRelatedPages,
                            modifier = Modifier.size(28.dp),
                        ) {
                            Icon(Icons.Outlined.Refresh, contentDescription = "Refresh related", modifier = Modifier.size(16.dp))
                        }
                    }

                    when (val rel = state.relatedState) {
                        is RelatedPagesState.Idle, is RelatedPagesState.Loading -> {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                CircularProgressIndicator(modifier = Modifier.size(14.dp), strokeWidth = 2.dp)
                                Text(
                                    "Finding related notes…",
                                    style = MaterialTheme.typography.bodyMedium,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                        is RelatedPagesState.LocalOnly -> {
                            Text(
                                "Sync this page first to discover semantically related notes.",
                                style = MaterialTheme.typography.bodyMedium,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        is RelatedPagesState.Offline -> {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                Icon(
                                    Icons.Outlined.CloudOff,
                                    contentDescription = null,
                                    modifier = Modifier.size(16.dp),
                                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                                Text(
                                    "AI needs a connection to show related pages.",
                                    style = MaterialTheme.typography.bodyMedium,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                        is RelatedPagesState.Unavailable -> {
                            Text(
                                rel.message,
                                style = MaterialTheme.typography.bodyMedium,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        is RelatedPagesState.Loaded -> {
                            if (rel.items.isEmpty()) {
                                Text(
                                    "No related pages found yet.",
                                    style = MaterialTheme.typography.bodyMedium,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            } else {
                                for (item in rel.items) {
                                    Surface(
                                        color = MaterialTheme.colorScheme.surfaceContainer,
                                        shape = RoundedCornerShape(8.dp),
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .clickable { onOpenPage(item.pageId) },
                                    ) {
                                        Column(
                                            modifier = Modifier.padding(12.dp),
                                            verticalArrangement = Arrangement.spacedBy(4.dp),
                                        ) {
                                            Row(
                                                verticalAlignment = Alignment.CenterVertically,
                                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                            ) {
                                                Text(item.icon ?: "📄")
                                                Text(
                                                    item.title.ifBlank { "Untitled" },
                                                    style = MaterialTheme.typography.bodyMedium,
                                                )
                                            }
                                            if (item.snippet.isNotBlank()) {
                                                HighlightedSnippetText(
                                                    snippet = item.snippet,
                                                    style = MaterialTheme.typography.labelMedium,
                                                )
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                Spacer(Modifier.height(36.dp))
            }
        }
    }

    if (showEmojiPicker) {
        EmojiPickerSheet(
            currentIcon = state.page?.icon,
            onSelect = viewModel::setIcon,
            onDismiss = { showEmojiPicker = false },
        )
    }

    if (showMoveDialog && state.page != null) {
        val currentId = state.page!!.id
        val excluded = remember(state.allActivePages, currentId) {
            PageTreeHelper.collectSubtreeIds(state.allActivePages, currentId)
        }
        PagePickerDialog(
            title = "Move page to",
            pages = state.allActivePages,
            excludedIds = excluded,
            allowRootOption = true,
            onSelect = { dest -> viewModel.movePage(dest?.id) },
            onDismiss = { showMoveDialog = false },
        )
    }

    if (showLinkDialog) {
        LinkInsertDialog(
            activePages = state.allActivePages,
            onInsert = viewModel::insertLinkInFocused,
            onDismiss = { showLinkDialog = false },
        )
    }

    if (showImageInsertDialog) {
        ImageEditDialog(
            initialAlt = "Image",
            initialUrl = "https://",
            onSave = { alt, url ->
                viewModel.convertFocusedToImage(alt = alt, url = url)
                showImageInsertDialog = false
            },
            onDismiss = { showImageInsertDialog = false },
        )
    }

    if (showAiTransformSheet) {
        AiTransformSheet(
            sourceText = aiSourceSnapshot.first,
            isSelection = aiSourceSnapshot.second,
            onRunTransform = viewModel::runAiTransform,
            onInsertBelow = viewModel::insertAiMarkdownBelow,
            onReplace = { md -> viewModel.replaceWithAiMarkdown(md, aiSourceSnapshot.second) },
            onOpenPage = { targetId ->
                showAiTransformSheet = false
                onOpenPage(targetId)
            },
            onDismiss = { showAiTransformSheet = false },
        )
    }

    if (showConflictDialog) {
        AlertDialog(
            onDismissRequest = { showConflictDialog = false },
            title = { Text("Conflict copy") },
            text = {
                Text(
                    "This page was created during sync because another device had overlapping edits on the original note. " +
                        "Review both notes, then remove the conflict label or delete this copy."
                )
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        viewModel.resolveConflictCopy()
                        showConflictDialog = false
                    }
                ) {
                    Text("Mark resolved")
                }
            },
            dismissButton = {
                TextButton(onClick = { showConflictDialog = false }) { Text("Close") }
            },
        )
    }

    if (showSyncErrorDialog) {
        AlertDialog(
            onDismissRequest = { showSyncErrorDialog = false },
            title = { Text("Sync rejected this page") },
            text = { Text(state.page?.syncError ?: "Unknown sync error") },
            confirmButton = {
                TextButton(onClick = { showSyncErrorDialog = false }) { Text("OK") }
            },
        )
    }
}
