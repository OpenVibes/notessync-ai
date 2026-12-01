package com.openvibes.notessync.ui.components

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.DriveFileMove
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.AutoAwesome
import androidx.compose.material.icons.outlined.ChevronRight
import androidx.compose.material.icons.outlined.CloudDone
import androidx.compose.material.icons.outlined.CloudOff
import androidx.compose.material.icons.outlined.DeleteOutline
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.EmojiEmotions
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.ExpandMore
import androidx.compose.material.icons.outlined.Home
import androidx.compose.material.icons.outlined.MoreHoriz
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material.icons.outlined.Star
import androidx.compose.material.icons.outlined.StarOutline
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.ModalDrawerSheet
import androidx.compose.material3.NavigationDrawerItem
import androidx.compose.material3.NavigationDrawerItemDefaults
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.openvibes.notessync.data.local.PageEntity
import com.openvibes.notessync.data.repository.PageTreeHelper
import com.openvibes.notessync.data.repository.PageTreeNode
import com.openvibes.notessync.data.sync.SyncStatus
import com.openvibes.notessync.util.ConflictTitleHelper
import com.openvibes.notessync.util.TimeUtil

private data class FlattenedTreeRow(
    val node: PageTreeNode,
    val isExpanded: Boolean,
)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SidebarDrawerContent(
    username: String?,
    activePages: List<PageEntity>,
    trashedCount: Int,
    selectedPageId: String?,
    currentRoute: String,
    syncStatus: SyncStatus,
    onNavigateHome: () -> Unit,
    onNavigateSearch: () -> Unit,
    onNavigateAskAi: () -> Unit,
    onNavigateTrash: () -> Unit,
    onNavigateSettings: () -> Unit,
    onOpenPage: (String) -> Unit,
    onCreatePage: (parentId: String?) -> Unit,
    onRenamePage: (pageId: String, newTitle: String) -> Unit,
    onChangeIcon: (pageId: String, icon: String?) -> Unit,
    onToggleFavorite: (pageId: String) -> Unit,
    onMovePage: (pageId: String, newParentId: String?) -> Unit,
    onMoveToTrash: (pageId: String) -> Unit,
    onSyncNow: () -> Unit,
) {
    val expandedState = remember { mutableStateMapOf<String, Boolean>() }
    var actionTargetPage by remember { mutableStateOf<PageEntity?>(null) }
    var renameTargetPage by remember { mutableStateOf<PageEntity?>(null) }
    var iconTargetPage by remember { mutableStateOf<PageEntity?>(null) }
    var moveTargetPage by remember { mutableStateOf<PageEntity?>(null) }
    var errorDetailPage by remember { mutableStateOf<PageEntity?>(null) }

    val treeRoots = remember(activePages) { PageTreeHelper.buildTree(activePages) }
    val favorites = remember(activePages) {
        activePages.filter { it.isFavorite }.sortedWith(PageTreeHelper.PAGE_ORDER_COMPARATOR)
    }

    val flattenedTree = remember(treeRoots, expandedState.toMap()) {
        val rows = mutableListOf<FlattenedTreeRow>()
        fun append(node: PageTreeNode) {
            val isExpanded = expandedState[node.page.id] ?: (node.depth == 0)
            rows.add(FlattenedTreeRow(node, isExpanded))
            if (isExpanded) {
                node.children.forEach(::append)
            }
        }
        treeRoots.forEach(::append)
        rows
    }

    ModalDrawerSheet(
        modifier = Modifier.width(308.dp),
        drawerContainerColor = MaterialTheme.colorScheme.surfaceContainer,
    ) {
        Column(
            modifier = Modifier
                .fillMaxHeight()
                .statusBarsPadding()
                .navigationBarsPadding(),
        ) {
            // Workspace Header
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 14.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = "NotesSync AI",
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.SemiBold,
                    )
                    if (!username.isNullOrBlank()) {
                        Text(
                            text = "@$username",
                            style = MaterialTheme.typography.labelMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
                IconButton(onClick = { onCreatePage(null) }) {
                    Icon(Icons.Outlined.Add, contentDescription = "New page")
                }
            }

            // Primary navigation items
            NavigationDrawerItem(
                label = { Text("Home") },
                icon = { Icon(Icons.Outlined.Home, contentDescription = null) },
                selected = currentRoute == "home",
                onClick = onNavigateHome,
                modifier = Modifier.padding(horizontal = 12.dp, vertical = 1.dp),
                colors = NavigationDrawerItemDefaults.colors(unselectedContainerColor = Color.Transparent),
            )
            NavigationDrawerItem(
                label = { Text("Search") },
                icon = { Icon(Icons.Outlined.Search, contentDescription = null) },
                selected = currentRoute == "search",
                onClick = onNavigateSearch,
                modifier = Modifier.padding(horizontal = 12.dp, vertical = 1.dp),
                colors = NavigationDrawerItemDefaults.colors(unselectedContainerColor = Color.Transparent),
            )
            NavigationDrawerItem(
                label = { Text("Ask AI") },
                icon = { Icon(Icons.Outlined.AutoAwesome, contentDescription = null) },
                selected = currentRoute.startsWith("ask_ai"),
                onClick = onNavigateAskAi,
                modifier = Modifier.padding(horizontal = 12.dp, vertical = 1.dp),
                colors = NavigationDrawerItemDefaults.colors(unselectedContainerColor = Color.Transparent),
            )

            Spacer(Modifier.height(6.dp))
            HorizontalDivider(modifier = Modifier.padding(horizontal = 16.dp))

            // Scrollable Favorites + Page tree
            LazyColumn(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .padding(vertical = 8.dp),
            ) {
                if (favorites.isNotEmpty()) {
                    item(key = "header-favorites") {
                        Text(
                            text = "FAVORITES",
                            style = MaterialTheme.typography.labelMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(horizontal = 18.dp, vertical = 6.dp),
                        )
                    }
                    items(favorites, key = { "fav-${it.id}" }) { page ->
                        SidebarPageRow(
                            page = page,
                            depth = 0,
                            hasChildren = false,
                            isExpanded = false,
                            isSelected = page.id == selectedPageId,
                            isConflict = ConflictTitleHelper.isConflictCopy(page.title),
                            onToggleExpand = {},
                            onClick = { onOpenPage(page.id) },
                            onLongClick = { actionTargetPage = page },
                        )
                    }
                    item(key = "fav-spacer") { Spacer(Modifier.height(8.dp)) }
                }

                item(key = "header-pages") {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(start = 18.dp, end = 8.dp, top = 4.dp, bottom = 2.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text(
                            text = "PAGES",
                            style = MaterialTheme.typography.labelMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        IconButton(
                            onClick = { onCreatePage(null) },
                            modifier = Modifier.size(28.dp),
                        ) {
                            Icon(
                                Icons.Outlined.Add,
                                contentDescription = "New top-level page",
                                modifier = Modifier.size(18.dp),
                            )
                        }
                    }
                }

                if (flattenedTree.isEmpty()) {
                    item(key = "empty-tree") {
                        Text(
                            text = "No pages yet. Tap + New page below.",
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(horizontal = 18.dp, vertical = 8.dp),
                        )
                    }
                } else {
                    items(flattenedTree, key = { "tree-${it.node.page.id}" }) { row ->
                        SidebarPageRow(
                            page = row.node.page,
                            depth = row.node.depth,
                            hasChildren = row.node.children.isNotEmpty(),
                            isExpanded = row.isExpanded,
                            isSelected = row.node.page.id == selectedPageId,
                            isConflict = row.node.isConflict,
                            onToggleExpand = {
                                expandedState[row.node.page.id] = !row.isExpanded
                            },
                            onClick = { onOpenPage(row.node.page.id) },
                            onLongClick = { actionTargetPage = row.node.page },
                        )
                    }
                }
            }

            HorizontalDivider(modifier = Modifier.padding(horizontal = 16.dp))

            // Footer actions
            NavigationDrawerItem(
                label = { Text("+ New page") },
                icon = { Icon(Icons.Outlined.Add, contentDescription = null) },
                selected = false,
                onClick = { onCreatePage(null) },
                modifier = Modifier.padding(horizontal = 12.dp, vertical = 1.dp),
                colors = NavigationDrawerItemDefaults.colors(unselectedContainerColor = Color.Transparent),
            )
            NavigationDrawerItem(
                label = {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text("Trash")
                        if (trashedCount > 0) {
                            Text(
                                text = trashedCount.toString(),
                                style = MaterialTheme.typography.labelMedium,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                },
                icon = { Icon(Icons.Outlined.DeleteOutline, contentDescription = null) },
                selected = currentRoute == "trash",
                onClick = onNavigateTrash,
                modifier = Modifier.padding(horizontal = 12.dp, vertical = 1.dp),
                colors = NavigationDrawerItemDefaults.colors(unselectedContainerColor = Color.Transparent),
            )
            NavigationDrawerItem(
                label = { Text("Settings") },
                icon = { Icon(Icons.Outlined.Settings, contentDescription = null) },
                selected = currentRoute == "settings",
                onClick = onNavigateSettings,
                modifier = Modifier.padding(horizontal = 12.dp, vertical = 1.dp),
                colors = NavigationDrawerItemDefaults.colors(unselectedContainerColor = Color.Transparent),
            )

            // Sync status line
            SyncStatusFooter(
                status = syncStatus,
                onClick = onSyncNow,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 10.dp),
            )
        }
    }

    // Long-press / overflow bottom sheet menu
    actionTargetPage?.let { target ->
        ModalBottomSheet(onDismissRequest = { actionTargetPage = null }) {
            Column(modifier = Modifier.padding(bottom = 24.dp)) {
                Text(
                    text = "${target.icon.orEmpty()} ${target.title.ifBlank { "Untitled" }}".trim(),
                    style = MaterialTheme.typography.titleMedium,
                    modifier = Modifier.padding(horizontal = 20.dp, vertical = 8.dp),
                )
                HorizontalDivider()
                if (!target.syncError.isNullOrBlank()) {
                    ListItem(
                        headlineContent = { Text("Sync error details", color = MaterialTheme.colorScheme.error) },
                        supportingContent = { Text(target.syncError, maxLines = 2, overflow = TextOverflow.Ellipsis) },
                        leadingContent = {
                            Icon(Icons.Outlined.ErrorOutline, contentDescription = null, tint = MaterialTheme.colorScheme.error)
                        },
                        modifier = Modifier.clickable {
                            actionTargetPage = null
                            errorDetailPage = target
                        },
                    )
                }
                ListItem(
                    headlineContent = { Text("Add sub-page") },
                    leadingContent = { Icon(Icons.Outlined.Add, contentDescription = null) },
                    modifier = Modifier.clickable {
                        actionTargetPage = null
                        expandedState[target.id] = true
                        onCreatePage(target.id)
                    },
                )
                ListItem(
                    headlineContent = { Text("Rename") },
                    leadingContent = { Icon(Icons.Outlined.Edit, contentDescription = null) },
                    modifier = Modifier.clickable {
                        actionTargetPage = null
                        renameTargetPage = target
                    },
                )
                ListItem(
                    headlineContent = { Text("Change icon") },
                    leadingContent = { Icon(Icons.Outlined.EmojiEmotions, contentDescription = null) },
                    modifier = Modifier.clickable {
                        actionTargetPage = null
                        iconTargetPage = target
                    },
                )
                ListItem(
                    headlineContent = {
                        Text(if (target.isFavorite) "Remove from Favorites" else "Add to Favorites")
                    },
                    leadingContent = {
                        Icon(
                            if (target.isFavorite) Icons.Outlined.Star else Icons.Outlined.StarOutline,
                            contentDescription = null,
                        )
                    },
                    modifier = Modifier.clickable {
                        actionTargetPage = null
                        onToggleFavorite(target.id)
                    },
                )
                ListItem(
                    headlineContent = { Text("Move to…") },
                    leadingContent = { Icon(Icons.AutoMirrored.Outlined.DriveFileMove, contentDescription = null) },
                    modifier = Modifier.clickable {
                        actionTargetPage = null
                        moveTargetPage = target
                    },
                )
                ListItem(
                    headlineContent = { Text("Move to Trash", color = MaterialTheme.colorScheme.error) },
                    leadingContent = {
                        Icon(Icons.Outlined.DeleteOutline, contentDescription = null, tint = MaterialTheme.colorScheme.error)
                    },
                    modifier = Modifier.clickable {
                        actionTargetPage = null
                        onMoveToTrash(target.id)
                    },
                )
            }
        }
    }

    renameTargetPage?.let { target ->
        var text by remember(target.id) { mutableStateOf(target.title) }
        AlertDialog(
            onDismissRequest = { renameTargetPage = null },
            title = { Text("Rename page") },
            text = {
                OutlinedTextField(
                    value = text,
                    onValueChange = { text = it.take(500) },
                    singleLine = true,
                    placeholder = { Text("Untitled") },
                    modifier = Modifier.fillMaxWidth(),
                )
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        onRenamePage(target.id, text)
                        renameTargetPage = null
                    }
                ) {
                    Text("Save")
                }
            },
            dismissButton = {
                TextButton(onClick = { renameTargetPage = null }) { Text("Cancel") }
            },
        )
    }

    iconTargetPage?.let { target ->
        EmojiPickerSheet(
            currentIcon = target.icon,
            onSelect = { emoji -> onChangeIcon(target.id, emoji) },
            onDismiss = { iconTargetPage = null },
        )
    }

    moveTargetPage?.let { target ->
        val excluded = remember(activePages, target.id) {
            PageTreeHelper.collectSubtreeIds(activePages, target.id)
        }
        PagePickerDialog(
            title = "Move \"${target.title.ifBlank { "Untitled" }}\" to",
            pages = activePages,
            excludedIds = excluded,
            allowRootOption = true,
            onSelect = { dest ->
                onMovePage(target.id, dest?.id)
            },
            onDismiss = { moveTargetPage = null },
        )
    }

    errorDetailPage?.let { target ->
        AlertDialog(
            onDismissRequest = { errorDetailPage = null },
            title = { Text("Sync rejected") },
            text = { Text(target.syncError ?: "Unknown sync error") },
            confirmButton = {
                TextButton(onClick = { errorDetailPage = null }) { Text("OK") }
            },
        )
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun SidebarPageRow(
    page: PageEntity,
    depth: Int,
    hasChildren: Boolean,
    isExpanded: Boolean,
    isSelected: Boolean,
    isConflict: Boolean,
    onToggleExpand: () -> Unit,
    onClick: () -> Unit,
    onLongClick: () -> Unit,
) {
    val bg = if (isSelected) MaterialTheme.colorScheme.surfaceVariant else Color.Transparent
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 8.dp, vertical = 1.dp)
            .clip(RoundedCornerShape(8.dp))
            .background(bg)
            .combinedClickable(
                onClick = onClick,
                onLongClick = onLongClick,
            )
            .padding(start = (6 + depth * 14).dp, end = 4.dp, top = 5.dp, bottom = 5.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (hasChildren) {
            IconButton(
                onClick = onToggleExpand,
                modifier = Modifier.size(22.dp),
            ) {
                Icon(
                    imageVector = if (isExpanded) Icons.Outlined.ExpandMore else Icons.Outlined.ChevronRight,
                    contentDescription = if (isExpanded) "Collapse" else "Expand",
                    modifier = Modifier.size(16.dp),
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        } else {
            Spacer(Modifier.width(22.dp))
        }

        Spacer(Modifier.width(4.dp))
        if (!page.icon.isNullOrBlank()) {
            Text(page.icon, style = MaterialTheme.typography.bodyMedium)
        } else {
            Icon(
                Icons.Outlined.Description,
                contentDescription = null,
                modifier = Modifier.size(16.dp),
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        Spacer(Modifier.width(8.dp))

        Text(
            text = page.title.ifBlank { "Untitled" },
            style = MaterialTheme.typography.bodyMedium,
            fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Normal,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )

        if (isConflict) {
            Spacer(Modifier.width(4.dp))
            ConflictBadge()
        }
        if (!page.syncError.isNullOrBlank()) {
            Spacer(Modifier.width(4.dp))
            Icon(
                Icons.Outlined.ErrorOutline,
                contentDescription = "Sync error",
                tint = MaterialTheme.colorScheme.error,
                modifier = Modifier.size(15.dp),
            )
        }

        IconButton(
            onClick = onLongClick,
            modifier = Modifier.size(24.dp),
        ) {
            Icon(
                Icons.Outlined.MoreHoriz,
                contentDescription = "Page options",
                modifier = Modifier.size(16.dp),
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

@Composable
fun SyncStatusFooter(
    status: SyncStatus,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Surface(
        onClick = onClick,
        color = MaterialTheme.colorScheme.surfaceVariant,
        shape = RoundedCornerShape(8.dp),
        modifier = modifier,
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            when (status) {
                is SyncStatus.Syncing -> {
                    CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
                }
                is SyncStatus.Synced -> {
                    Icon(
                        Icons.Outlined.CloudDone,
                        contentDescription = null,
                        modifier = Modifier.size(16.dp),
                        tint = MaterialTheme.colorScheme.primary,
                    )
                }
                is SyncStatus.Offline -> {
                    Icon(
                        Icons.Outlined.CloudOff,
                        contentDescription = null,
                        modifier = Modifier.size(16.dp),
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                is SyncStatus.Error -> {
                    Icon(
                        Icons.Outlined.ErrorOutline,
                        contentDescription = null,
                        modifier = Modifier.size(16.dp),
                        tint = MaterialTheme.colorScheme.error,
                    )
                }
            }

            val label = buildString {
                when (status) {
                    is SyncStatus.Syncing -> append("Syncing…")
                    is SyncStatus.Synced -> {
                        append("Synced")
                        val rel = TimeUtil.formatRelativeTime(status.lastSyncAt)
                        if (rel.isNotEmpty()) append(" · $rel")
                    }
                    is SyncStatus.Offline -> append("Offline")
                    is SyncStatus.Error -> append("Error: ${status.message}")
                }
                if (status.pendingCount > 0) append(" · ${status.pendingCount} pending")
                if (status.conflictCount > 0) append(" · ${status.conflictCount} conflict")
            }

            Text(
                text = label,
                style = MaterialTheme.typography.labelMedium,
                color = if (status is SyncStatus.Error) {
                    MaterialTheme.colorScheme.error
                } else {
                    MaterialTheme.colorScheme.onSurfaceVariant
                },
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}
