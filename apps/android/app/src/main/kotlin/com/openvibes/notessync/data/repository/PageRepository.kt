package com.openvibes.notessync.data.repository

import androidx.room.withTransaction
import com.openvibes.notessync.data.local.FtsQuerySanitizer
import com.openvibes.notessync.data.local.NotesDatabase
import com.openvibes.notessync.data.local.PageEntity
import com.openvibes.notessync.data.sync.SyncCoordinator
import com.openvibes.notessync.util.ConflictTitleHelper
import com.openvibes.notessync.util.TimeUtil
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.map

class PageRepository(
    private val database: NotesDatabase,
    private val syncCoordinator: SyncCoordinator,
) {
    private val dao = database.pageDao()

    fun observeAllNonPurged(): Flow<List<PageEntity>> = dao.observeAllNonPurged()

    fun observeActivePages(): Flow<List<PageEntity>> =
        dao.observeAllNonPurged().map { PageTreeHelper.activePages(it) }

    fun observeTrashedPages(): Flow<List<PageEntity>> =
        dao.observeAllNonPurged().map { PageTreeHelper.trashedPages(it) }

    fun observePage(id: String): Flow<PageEntity?> = dao.observeById(id)

    suspend fun getPage(id: String): PageEntity? = dao.getById(id)

    suspend fun getAllActivePages(): List<PageEntity> =
        PageTreeHelper.activePages(dao.getAllNonPurged())

    suspend fun createPage(
        parentId: String? = null,
        title: String = "",
        icon: String? = null,
        content: String = "",
    ): PageEntity {
        val now = TimeUtil.nowUtcMs()
        val created = database.withTransaction {
            val allActive = PageTreeHelper.activePages(dao.getAllNonPurged())
            val siblings = allActive.filter { it.parentId == parentId }
            val sortOrder = PageTreeHelper.nextAppendSortOrder(siblings)
            val entity = PageEntity(
                id = TimeUtil.newUuid(),
                parentId = parentId,
                title = title.take(MAX_TITLE_CHARS),
                icon = icon,
                content = content,
                sortOrder = sortOrder,
                isFavorite = false,
                createdAt = now,
                updatedAt = now,
                deletedAt = null,
                purged = false,
                rev = 0,
                seq = 0,
                baseRev = 0,
                dirty = true,
                localVersion = 1,
                syncError = null,
            )
            dao.upsert(entity)
            entity
        }
        syncCoordinator.scheduleDebouncedEditSync()
        return created
    }

    suspend fun updateTitleAndContent(
        pageId: String,
        title: String,
        content: String,
    ): Int? {
        val trimmedTitle = title.take(MAX_TITLE_CHARS)
        val now = TimeUtil.nowUtcMs()
        var changed = false
        var version: Int? = null
        database.withTransaction {
            val current = dao.getById(pageId) ?: return@withTransaction
            version = current.localVersion
            if (current.title == trimmedTitle && current.content == content) return@withTransaction
            version = current.localVersion + 1
            dao.upsert(
                current.copy(
                    title = trimmedTitle,
                    content = content,
                    updatedAt = now,
                    dirty = true,
                    localVersion = current.localVersion + 1,
                    syncError = null,
                )
            )
            changed = true
        }
        if (changed) {
            syncCoordinator.scheduleDebouncedEditSync()
        }
        return version
    }

    suspend fun renamePage(pageId: String, newTitle: String) {
        val trimmedTitle = newTitle.take(MAX_TITLE_CHARS)
        val now = TimeUtil.nowUtcMs()
        database.withTransaction {
            val current = dao.getById(pageId) ?: return@withTransaction
            dao.upsert(
                current.copy(
                    title = trimmedTitle,
                    updatedAt = now,
                    dirty = true,
                    localVersion = current.localVersion + 1,
                    syncError = null,
                )
            )
        }
        syncCoordinator.scheduleDebouncedEditSync()
    }

    suspend fun resolveConflictSuffix(pageId: String) {
        val current = dao.getById(pageId) ?: return
        val resolved = ConflictTitleHelper.stripConflictSuffix(current.title)
        if (resolved != current.title) {
            renamePage(pageId, resolved)
        }
    }

    suspend fun setIcon(pageId: String, icon: String?) {
        val now = TimeUtil.nowUtcMs()
        database.withTransaction {
            val current = dao.getById(pageId) ?: return@withTransaction
            if (current.icon == icon) return@withTransaction
            dao.upsert(
                current.copy(
                    icon = icon,
                    updatedAt = now,
                    dirty = true,
                    localVersion = current.localVersion + 1,
                    syncError = null,
                )
            )
        }
        syncCoordinator.scheduleDebouncedEditSync()
    }

    suspend fun toggleFavorite(pageId: String) {
        val now = TimeUtil.nowUtcMs()
        database.withTransaction {
            val current = dao.getById(pageId) ?: return@withTransaction
            dao.upsert(
                current.copy(
                    isFavorite = !current.isFavorite,
                    updatedAt = now,
                    dirty = true,
                    localVersion = current.localVersion + 1,
                    syncError = null,
                )
            )
        }
        syncCoordinator.scheduleDebouncedEditSync()
    }

    suspend fun movePage(pageId: String, newParentId: String?): Boolean {
        val now = TimeUtil.nowUtcMs()
        var moved = false
        database.withTransaction {
            val all = dao.getAllNonPurged()
            val current = all.find { it.id == pageId } ?: return@withTransaction
            if (current.parentId == newParentId) return@withTransaction

            val subtreeIds = PageTreeHelper.collectSubtreeIds(all, pageId)
            if (newParentId != null && newParentId in subtreeIds) {
                return@withTransaction
            }

            val active = PageTreeHelper.activePages(all)
            val targetSiblings = active.filter { it.parentId == newParentId && it.id != pageId }
            val sortOrder = PageTreeHelper.nextAppendSortOrder(targetSiblings)

            dao.upsert(
                current.copy(
                    parentId = newParentId,
                    sortOrder = sortOrder,
                    updatedAt = now,
                    dirty = true,
                    localVersion = current.localVersion + 1,
                    syncError = null,
                )
            )
            moved = true
        }
        if (moved) {
            syncCoordinator.scheduleDebouncedEditSync()
        }
        return moved
    }

    suspend fun moveToTrash(pageId: String) {
        val now = TimeUtil.nowUtcMs()
        database.withTransaction {
            val current = dao.getById(pageId) ?: return@withTransaction
            if (current.deletedAt != null) return@withTransaction
            dao.upsert(
                current.copy(
                    deletedAt = now,
                    updatedAt = now,
                    dirty = true,
                    localVersion = current.localVersion + 1,
                    syncError = null,
                )
            )
        }
        syncCoordinator.scheduleDebouncedEditSync()
    }

    suspend fun restoreFromTrash(pageId: String) {
        val now = TimeUtil.nowUtcMs()
        database.withTransaction {
            val current = dao.getById(pageId) ?: return@withTransaction
            if (current.deletedAt == null) return@withTransaction
            dao.upsert(
                current.copy(
                    deletedAt = null,
                    updatedAt = now,
                    dirty = true,
                    localVersion = current.localVersion + 1,
                    syncError = null,
                )
            )
        }
        syncCoordinator.scheduleDebouncedEditSync()
    }

    suspend fun purgePage(pageId: String) {
        val now = TimeUtil.nowUtcMs()
        var needsSync = false
        database.withTransaction {
            val all = dao.getAllNonPurged()
            val root = all.find { it.id == pageId } ?: return@withTransaction
            val subtreeIds = PageTreeHelper.collectSubtreeIds(all, pageId)
            val byId = all.associateBy { it.id }

            if (root.rev == 0) {
                // Never synced: delete root and unsynced descendants locally;
                // if any descendant somehow had rev > 0, purge it via sync.
                val unsyncedIds = subtreeIds.filter { (byId[it]?.rev ?: 0) == 0 }
                if (unsyncedIds.isNotEmpty()) {
                    dao.deleteByIds(unsyncedIds)
                }
                val syncedDescendants = subtreeIds.mapNotNull { byId[it] }.filter { it.rev > 0 }
                for (desc in syncedDescendants) {
                    dao.upsert(
                        desc.copy(
                            title = "",
                            content = "",
                            icon = null,
                            deletedAt = desc.deletedAt ?: now,
                            updatedAt = now,
                            purged = true,
                            dirty = true,
                            localVersion = desc.localVersion + 1,
                            syncError = null,
                        )
                    )
                    needsSync = true
                }
            } else {
                // Pushing purged=true on root deletes root + descendants on server.
                // Delete rev==0 descendants locally now, hide synced descendants locally, and push root.
                val unsyncedIds = subtreeIds.filter { it != pageId && (byId[it]?.rev ?: 0) == 0 }
                if (unsyncedIds.isNotEmpty()) {
                    dao.deleteByIds(unsyncedIds)
                }
                for (descId in subtreeIds) {
                    if (descId == pageId) continue
                    val desc = byId[descId] ?: continue
                    if (desc.rev > 0) {
                        dao.upsert(
                            desc.copy(
                                purged = true,
                                dirty = false,
                                title = "",
                                content = "",
                                icon = null,
                            )
                        )
                    }
                }
                dao.upsert(
                    root.copy(
                        title = "",
                        content = "",
                        icon = null,
                        deletedAt = root.deletedAt ?: now,
                        updatedAt = now,
                        purged = true,
                        dirty = true,
                        localVersion = root.localVersion + 1,
                        syncError = null,
                    )
                )
                needsSync = true
            }
        }
        if (needsSync) {
            syncCoordinator.triggerSyncNow()
        } else {
            syncCoordinator.scheduleDebouncedEditSync()
        }
    }

    suspend fun emptyTrash() {
        val trashed = PageTreeHelper.trashedPages(dao.getAllNonPurged())
        for (page in trashed) {
            purgePage(page.id)
        }
    }

    suspend fun clearAllLocalPages() {
        dao.deleteAll()
    }

    suspend fun searchLocal(query: String, includeTrash: Boolean = false): List<PageEntity> {
        val trimmed = query.trim()
        if (trimmed.isEmpty()) return emptyList()

        val ftsQuery = FtsQuerySanitizer.toFtsMatchQuery(trimmed)
        val rawMatches = if (ftsQuery != null) {
            dao.searchFts(ftsQuery)
        } else {
            dao.searchLikeFallback("%$trimmed%")
        }

        if (includeTrash) return rawMatches
        val allNonPurged = dao.getAllNonPurged()
        val hiddenIds = PageTreeHelper.hiddenTrashedSubtreeIds(allNonPurged)
        return rawMatches.filter { it.id !in hiddenIds }
    }

    companion object {
        const val MAX_TITLE_CHARS = 500
    }
}
