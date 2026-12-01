package com.openvibes.notessync.data.sync

import com.openvibes.notessync.data.local.PageEntity
import com.openvibes.notessync.data.remote.ApiException
import com.openvibes.notessync.data.remote.PageDto
import com.openvibes.notessync.data.remote.SyncChangeResultDto
import com.openvibes.notessync.data.remote.SyncPushRequest
import com.openvibes.notessync.util.TimeUtil
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

class SyncEngine(
    private val pageStore: PageSyncStore,
    private val remoteApi: SyncRemoteApi,
    private val metadataStore: SyncMetadataStore,
) {
    private val syncMutex = Mutex()
    private val _status = MutableStateFlow<SyncStatus>(SyncStatus.Synced(lastSyncAt = null))
    val status: StateFlow<SyncStatus> = _status.asStateFlow()

    suspend fun refreshStatusCounts() {
        val pending = pageStore.countDirty()
        val conflicts = pageStore.countConflicts()
        val current = _status.value
        _status.value = when (current) {
            is SyncStatus.Synced -> current.copy(pendingCount = pending, conflictCount = conflicts)
            is SyncStatus.Syncing -> current.copy(pendingCount = pending, conflictCount = conflicts)
            is SyncStatus.Offline -> current.copy(pendingCount = pending, conflictCount = conflicts)
            is SyncStatus.Error -> current.copy(pendingCount = pending, conflictCount = conflicts)
        }
    }

    suspend fun syncNow(): SyncResult = syncMutex.withLock {
        if (!metadataStore.hasCredentials()) {
            val pending = pageStore.countDirty()
            val conflicts = pageStore.countConflicts()
            val status = SyncStatus.Error("Sign in required", pending, conflicts)
            _status.value = status
            return@withLock SyncResult.Error(status.message)
        }

        _status.value = SyncStatus.Syncing(
            pendingCount = pageStore.countDirty(),
            conflictCount = pageStore.countConflicts(),
        )

        try {
            val deviceId = metadataStore.getDeviceId()
            pushDirtyPages(deviceId)
            pullRemoteChanges()

            val syncedAt = TimeUtil.nowUtcMs()
            metadataStore.setLastSyncAt(syncedAt)

            val pendingAfter = pageStore.countDirty()
            val conflictsAfter = pageStore.countConflicts()
            _status.value = SyncStatus.Synced(syncedAt, pendingAfter, conflictsAfter)
            SyncResult.Success(pendingAfter, conflictsAfter)
        } catch (e: ApiException.Unauthorized) {
            val pending = pageStore.countDirty()
            val conflicts = pageStore.countConflicts()
            val msg = "Session expired. Sign in again."
            _status.value = SyncStatus.Error(msg, pending, conflicts)
            SyncResult.Error(msg)
        } catch (e: ApiException.NetworkError) {
            val pending = pageStore.countDirty()
            val conflicts = pageStore.countConflicts()
            _status.value = SyncStatus.Offline(pending, conflicts)
            SyncResult.Offline
        } catch (e: Exception) {
            val pending = pageStore.countDirty()
            val conflicts = pageStore.countConflicts()
            val msg = e.message ?: "Sync failed"
            _status.value = SyncStatus.Error(msg, pending, conflicts)
            SyncResult.Error(msg)
        }
    }

    private suspend fun pushDirtyPages(deviceId: String) {
        var iterations = 0
        var lastBatchIds = emptySet<String>()

        while (iterations < MAX_PUSH_ITERATIONS) {
            iterations++
            val dirtyPages = pageStore.getDirtyPages()
            if (dirtyPages.isEmpty()) break

            val ordered = topologicalSortParentsFirst(dirtyPages)
            val batch = ordered.take(PUSH_BATCH_LIMIT)
            val batchIds = batch.map { it.id }.toSet()
            val snapshotVersions = batch.associate { it.id to it.localVersion }

            val response = remoteApi.push(
                SyncPushRequest(
                    deviceId = deviceId,
                    changes = batch.map { it.toSyncChangeDto() },
                )
            )

            pageStore.runInTransaction {
                for (result in response.results) {
                    val snapshotVersion = snapshotVersions[result.id] ?: continue
                    applyPushResult(result, snapshotVersion)
                }
            }

            val remainingDirty = pageStore.getDirtyPages()
            if (remainingDirty.isEmpty()) break

            val remainingIds = remainingDirty.map { it.id }.toSet()
            // Stop looping if the only remaining dirty pages were just pushed (meaning the user
            // edited them mid-flight; the debounced edit sync will pick those up cleanly).
            if (remainingIds.all { it in batchIds } && (ordered.size <= PUSH_BATCH_LIMIT || remainingIds == lastBatchIds)) {
                break
            }
            lastBatchIds = batchIds
        }
    }

    private suspend fun pullRemoteChanges() {
        var cursor = metadataStore.getCursor()
        var hasMore = true
        var iterations = 0

        while (hasMore && iterations < MAX_PULL_ITERATIONS) {
            iterations++
            val response = remoteApi.pull(since = cursor, limit = PULL_BATCH_LIMIT)
            pageStore.runInTransaction {
                for (remotePage in response.pages) {
                    applyPullPage(remotePage)
                }
            }
            cursor = response.cursor
            metadataStore.setCursor(cursor)
            hasMore = response.hasMore
        }
    }

    private suspend fun applyPushResult(
        result: SyncChangeResultDto,
        snapshotVersion: Int,
    ) {
        val current = pageStore.getById(result.id)
        when (result.status) {
            "applied", "merged", "conflict" -> {
                val serverPage = result.page
                if (serverPage != null) {
                    if (serverPage.purged) {
                        if (current == null || current.localVersion == snapshotVersion) {
                            pageStore.deleteById(result.id)
                        } else {
                            pageStore.upsert(
                                current.copy(
                                    baseRev = serverPage.rev,
                                    rev = serverPage.rev,
                                    seq = serverPage.seq,
                                    dirty = true,
                                    syncError = null,
                                )
                            )
                        }
                    } else if (current != null && current.localVersion != snapshotVersion) {
                        // Edited while push was in flight: keep local edits & dirty, update base_rev
                        pageStore.upsert(
                            current.copy(
                                baseRev = serverPage.rev,
                                rev = serverPage.rev,
                                seq = serverPage.seq,
                                dirty = true,
                                syncError = null,
                            )
                        )
                    } else {
                        pageStore.upsert(
                            serverPage.toEntity(
                                baseRev = serverPage.rev,
                                dirty = false,
                                localVersion = current?.localVersion ?: 0,
                                syncError = null,
                            )
                        )
                    }
                }

                val conflictCopy = result.conflictCopy
                if (conflictCopy != null && !conflictCopy.purged) {
                    pageStore.upsert(
                        conflictCopy.toEntity(
                            baseRev = conflictCopy.rev,
                            dirty = false,
                            localVersion = 0,
                            syncError = null,
                        )
                    )
                }
            }

            "rejected" -> {
                if (current != null) {
                    if (current.localVersion == snapshotVersion) {
                        pageStore.upsert(
                            current.copy(
                                dirty = false,
                                syncError = result.error ?: "rejected",
                            )
                        )
                    } else {
                        pageStore.upsert(
                            current.copy(
                                dirty = true,
                                syncError = null,
                            )
                        )
                    }
                }
            }
        }
    }

    private suspend fun applyPullPage(remotePage: PageDto) {
        val local = pageStore.getById(remotePage.id)
        if (remotePage.purged) {
            if (local == null || !local.dirty) {
                pageStore.deleteById(remotePage.id)
            }
            return
        }

        if (local == null) {
            pageStore.upsert(
                remotePage.toEntity(
                    baseRev = remotePage.rev,
                    dirty = false,
                    localVersion = 0,
                    syncError = null,
                )
            )
        } else if (!local.dirty) {
            pageStore.upsert(
                remotePage.toEntity(
                    baseRev = remotePage.rev,
                    dirty = false,
                    localVersion = local.localVersion,
                    syncError = null,
                )
            )
        }
        // If local.dirty == true, preserve local edits and base_rev for the next push merge.
    }

    companion object {
        const val PUSH_BATCH_LIMIT = 100
        const val PULL_BATCH_LIMIT = 500
        private const val MAX_PUSH_ITERATIONS = 50
        private const val MAX_PULL_ITERATIONS = 200

        /**
         * Ensures parents appear before children when both are dirty so newly created offline
         * sub-pages don't get rejected on push before their parent exists on the server.
         */
        fun topologicalSortParentsFirst(pages: List<PageEntity>): List<PageEntity> {
            val byId = pages.associateBy { it.id }
            val result = ArrayList<PageEntity>(pages.size)
            val state = HashMap<String, Int>(pages.size) // 1 = visiting, 2 = visited

            fun visit(page: PageEntity) {
                when (state[page.id]) {
                    2, 1 -> return
                }
                state[page.id] = 1
                val parentId = page.parentId
                if (parentId != null) {
                    val parent = byId[parentId]
                    if (parent != null) {
                        visit(parent)
                    }
                }
                state[page.id] = 2
                result.add(page)
            }

            pages.sortedWith(compareBy<PageEntity>({ it.createdAt }, { it.id }))
                .forEach(::visit)
            return result
        }
    }
}
