package com.openvibes.notessync.data.sync

import com.openvibes.notessync.data.local.PageEntity
import com.openvibes.notessync.data.remote.PageDto
import com.openvibes.notessync.data.remote.SyncChangeResultDto
import com.openvibes.notessync.data.remote.SyncPullResponse
import com.openvibes.notessync.data.remote.SyncPushRequest
import com.openvibes.notessync.data.remote.SyncPushResponse
import com.openvibes.notessync.util.ConflictTitleHelper
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SyncEngineTest {

    private class FakePageSyncStore(initial: List<PageEntity> = emptyList()) : PageSyncStore {
        val pages = LinkedHashMap<String, PageEntity>().apply {
            initial.forEach { put(it.id, it) }
        }

        override suspend fun <T> runInTransaction(block: suspend () -> T): T = block()

        override suspend fun getDirtyPages(): List<PageEntity> =
            pages.values.filter { it.dirty }

        override suspend fun getById(id: String): PageEntity? = pages[id]

        override suspend fun upsert(page: PageEntity) {
            pages[page.id] = page
        }

        override suspend fun deleteById(id: String) {
            pages.remove(id)
        }

        override suspend fun countDirty(): Int = pages.values.count { it.dirty }

        override suspend fun countConflicts(): Int = pages.values.count {
            !it.purged && it.deletedAt == null && ConflictTitleHelper.isConflictCopy(it.title)
        }
    }

    private class FakeSyncMetadataStore(
        var loggedIn: Boolean = true,
        var deviceId: String = "device-1",
        var cursorValue: Long = 0L,
        var lastSync: String? = null,
    ) : SyncMetadataStore {
        override suspend fun hasCredentials(): Boolean = loggedIn
        override suspend fun getDeviceId(): String = deviceId
        override suspend fun getCursor(): Long = cursorValue
        override suspend fun setCursor(cursor: Long) {
            cursorValue = cursor
        }
        override suspend fun setLastSyncAt(isoTimestamp: String) {
            lastSync = isoTimestamp
        }
    }

    private class FakeSyncRemoteApi(
        private val onPush: suspend (SyncPushRequest) -> SyncPushResponse = { SyncPushResponse(emptyList(), 0) },
        private val onPull: suspend (Long, Int) -> SyncPullResponse = { since, _ -> SyncPullResponse(emptyList(), since, false) },
    ) : SyncRemoteApi {
        val pushRequests = mutableListOf<SyncPushRequest>()
        val pullCalls = mutableListOf<Pair<Long, Int>>()

        override suspend fun push(request: SyncPushRequest): SyncPushResponse {
            pushRequests.add(request)
            return onPush(request)
        }

        override suspend fun pull(since: Long, limit: Int): SyncPullResponse {
            pullCalls.add(since to limit)
            return onPull(since, limit)
        }
    }

    private fun localPage(
        id: String = "p1",
        parentId: String? = null,
        title: String = "Note",
        content: String = "Body\n",
        rev: Int = 0,
        baseRev: Int = 0,
        seq: Int = 0,
        dirty: Boolean = true,
        localVersion: Int = 1,
        purged: Boolean = false,
        createdAt: String = "2026-12-01T10:00:00.000Z",
    ) = PageEntity(
        id = id,
        parentId = parentId,
        title = title,
        icon = null,
        content = content,
        sortOrder = 1024.0,
        isFavorite = false,
        createdAt = createdAt,
        updatedAt = "2026-12-01T10:01:00.000Z",
        deletedAt = null,
        purged = purged,
        rev = rev,
        seq = seq,
        baseRev = baseRev,
        dirty = dirty,
        localVersion = localVersion,
        syncError = null,
    )

    private fun dto(
        id: String = "p1",
        parentId: String? = null,
        title: String = "Note",
        content: String = "Body\n",
        rev: Int = 1,
        seq: Int = 1,
        purged: Boolean = false,
        sortOrder: Double = 1024.0,
    ) = PageDto(
        id = id,
        parentId = parentId,
        title = title,
        icon = null,
        content = content,
        sortOrder = sortOrder,
        isFavorite = false,
        createdAt = "2026-12-01T10:00:00.000Z",
        updatedAt = "2026-12-01T10:01:00.000Z",
        deletedAt = null,
        purged = purged,
        rev = rev,
        seq = seq,
    )

    @Test
    fun pushAppliedUpdatesLocalRevAndClearsDirty() = runTest {
        val store = FakePageSyncStore(listOf(localPage(id = "p1", rev = 0, baseRev = 0, dirty = true)))
        val meta = FakeSyncMetadataStore()
        val serverDto = dto(id = "p1", rev = 1, seq = 10)
        val api = FakeSyncRemoteApi(
            onPush = { req ->
                SyncPushResponse(
                    results = listOf(SyncChangeResultDto(id = "p1", status = "applied", page = serverDto)),
                    cursor = 10L,
                )
            },
            onPull = { since, _ ->
                // Cursor should still be 0 during pull so interleaved remote changes aren't skipped
                assertEquals(0L, since)
                SyncPullResponse(pages = listOf(serverDto), cursor = 10L, hasMore = false)
            },
        )

        val engine = SyncEngine(store, api, meta)
        val res = engine.syncNow()

        assertTrue(res is SyncResult.Success)
        val saved = store.pages["p1"]!!
        assertFalse(saved.dirty)
        assertEquals(1, saved.rev)
        assertEquals(1, saved.baseRev)
        assertEquals(10, saved.seq)
        assertEquals(10L, meta.cursorValue)
    }

    @Test
    fun pushMergedAdoptsMergedContentFromServer() = runTest {
        val store = FakePageSyncStore(
            listOf(localPage(id = "p1", content = "Client line\n", rev = 2, baseRev = 2, dirty = true))
        )
        val meta = FakeSyncMetadataStore(cursorValue = 5L)
        val mergedDto = dto(id = "p1", content = "Server line\nClient line\n", rev = 4, seq = 12)
        val api = FakeSyncRemoteApi(
            onPush = {
                SyncPushResponse(
                    results = listOf(SyncChangeResultDto(id = "p1", status = "merged", page = mergedDto)),
                    cursor = 12L,
                )
            },
            onPull = { _, _ -> SyncPullResponse(emptyList(), 12L, false) },
        )

        val engine = SyncEngine(store, api, meta)
        engine.syncNow()

        val saved = store.pages["p1"]!!
        assertEquals("Server line\nClient line\n", saved.content)
        assertEquals(4, saved.rev)
        assertEquals(4, saved.baseRev)
        assertFalse(saved.dirty)
    }

    @Test
    fun pushConflictAdoptsServerPageAndInsertsConflictCopy() = runTest {
        val store = FakePageSyncStore(
            listOf(localPage(id = "p1", title = "Plan", content = "Local edit\n", rev = 1, baseRev = 1, dirty = true))
        )
        val meta = FakeSyncMetadataStore()
        val serverOriginal = dto(id = "p1", title = "Plan", content = "Server edit\n", rev = 2, seq = 20)
        val conflictCopy = dto(
            id = "c1",
            title = "Plan (conflict copy)",
            content = "Local edit\n",
            rev = 1,
            seq = 21,
            sortOrder = 2048.0,
        )
        val api = FakeSyncRemoteApi(
            onPush = {
                SyncPushResponse(
                    results = listOf(
                        SyncChangeResultDto(
                            id = "p1",
                            status = "conflict",
                            page = serverOriginal,
                            conflictCopy = conflictCopy,
                        )
                    ),
                    cursor = 21L,
                )
            },
            onPull = { _, _ -> SyncPullResponse(emptyList(), 21L, false) },
        )

        val engine = SyncEngine(store, api, meta)
        val res = engine.syncNow() as SyncResult.Success

        assertEquals(0, res.pendingCount)
        assertEquals(1, res.conflictCount)
        assertEquals("Server edit\n", store.pages["p1"]!!.content)
        assertFalse(store.pages["p1"]!!.dirty)
        assertEquals("Plan (conflict copy)", store.pages["c1"]!!.title)
        assertEquals("Local edit\n", store.pages["c1"]!!.content)
        assertFalse(store.pages["c1"]!!.dirty)
        assertEquals(1, store.pages["c1"]!!.baseRev)
    }

    @Test
    fun pushRejectedKeepsLocalCopyClearsDirtyAndStoresSyncError() = runTest {
        val store = FakePageSyncStore(
            listOf(localPage(id = "p1", parentId = "p1", dirty = true, localVersion = 3))
        )
        val meta = FakeSyncMetadataStore()
        val api = FakeSyncRemoteApi(
            onPush = {
                SyncPushResponse(
                    results = listOf(
                        SyncChangeResultDto(
                            id = "p1",
                            status = "rejected",
                            error = "cycle: parent_id creates a cycle",
                        )
                    ),
                    cursor = 0L,
                )
            },
        )

        val engine = SyncEngine(store, api, meta)
        engine.syncNow()

        val saved = store.pages["p1"]!!
        assertFalse(saved.dirty)
        assertEquals("cycle: parent_id creates a cycle", saved.syncError)
        assertEquals("p1", saved.parentId)
    }

    @Test
    fun editsDuringPushKeepLocalEditsKeepDirtyAndAdvanceBaseRev() = runTest {
        val store = FakePageSyncStore(
            listOf(localPage(id = "p1", content = "V1\n", rev = 1, baseRev = 1, dirty = true, localVersion = 1))
        )
        val meta = FakeSyncMetadataStore()
        val pushEntered = CompletableDeferred<Unit>()
        val allowPushResponse = CompletableDeferred<Unit>()

        val serverV2 = dto(id = "p1", content = "V1\n", rev = 2, seq = 15)
        val api = FakeSyncRemoteApi(
            onPush = {
                pushEntered.complete(Unit)
                allowPushResponse.await()
                SyncPushResponse(
                    results = listOf(SyncChangeResultDto(id = "p1", status = "applied", page = serverV2)),
                    cursor = 15L,
                )
            },
            onPull = { _, _ ->
                SyncPullResponse(
                    pages = listOf(dto(id = "p1", content = "Remote V2\n", rev = 2, seq = 15)),
                    cursor = 15L,
                    hasMore = false,
                )
            },
        )

        val engine = SyncEngine(store, api, meta)
        val syncJob = async { engine.syncNow() }

        pushEntered.await()
        // Simulate user editing while push is in flight
        store.upsert(store.pages["p1"]!!.copy(content = "V1 + typed mid-flight\n", dirty = true, localVersion = 2))
        allowPushResponse.complete(Unit)

        val res = syncJob.await() as SyncResult.Success
        val saved = store.pages["p1"]!!
        assertEquals("V1 + typed mid-flight\n", saved.content)
        assertTrue(saved.dirty)
        assertEquals(2, saved.baseRev) // Advanced to server rev so next push merges cleanly
        assertEquals(1, res.pendingCount)
    }

    @Test
    fun pullLeavesDirtyPagesAloneWhileUpdatingCleanPages() = runTest {
        val dirtyLocal = localPage(id = "dirty", title = "Local Unsynced", content = "Draft\n", rev = 1, baseRev = 1, dirty = true)
        val cleanLocal = localPage(id = "clean", title = "Old Title", content = "Old\n", rev = 1, baseRev = 1, dirty = false)
        val store = FakePageSyncStore(listOf(dirtyLocal, cleanLocal))
        val meta = FakeSyncMetadataStore(cursorValue = 5L)

        val api = FakeSyncRemoteApi(
            onPush = {
                // Suppose dirty wasn't changed or simulate pull directly after edited-in-flight;
                // here make dirty page not pushed or skip by using rejected/mid-flight, or test pull directly:
                SyncPushResponse(
                    results = listOf(
                        SyncChangeResultDto(
                            id = "dirty",
                            status = "applied",
                            page = dto(id = "dirty", title = "Local Unsynced", content = "Draft\n", rev = 2, seq = 6),
                        )
                    ),
                    cursor = 6L,
                )
            },
            onPull = { since, _ ->
                assertEquals(5L, since)
                // Simulate dirty edit right before pull applies, or another page edited mid-sync
                store.upsert(store.pages["dirty"]!!.copy(title = "Edited right before pull", dirty = true, localVersion = 99))
                SyncPullResponse(
                    pages = listOf(
                        dto(id = "dirty", title = "Server Overwrite Attempt", content = "Server\n", rev = 3, seq = 7),
                        dto(id = "clean", title = "New Server Title", content = "New\n", rev = 2, seq = 8),
                    ),
                    cursor = 8L,
                    hasMore = false,
                )
            },
        )

        val engine = SyncEngine(store, api, meta)
        engine.syncNow()

        assertEquals("Edited right before pull", store.pages["dirty"]!!.title)
        assertTrue(store.pages["dirty"]!!.dirty)
        assertEquals("New Server Title", store.pages["clean"]!!.title)
        assertFalse(store.pages["clean"]!!.dirty)
        assertEquals(2, store.pages["clean"]!!.baseRev)
        assertEquals(8L, meta.cursorValue)
    }

    @Test
    fun purgeDeletesLocallyOnPushAndPull() = runTest {
        val toPurge = localPage(id = "p-del", rev = 2, baseRev = 2, purged = true, dirty = true)
        val remotePurgedClean = localPage(id = "p-remote-del", rev = 1, baseRev = 1, purged = false, dirty = false)
        val store = FakePageSyncStore(listOf(toPurge, remotePurgedClean))
        val meta = FakeSyncMetadataStore(cursorValue = 1L)

        val api = FakeSyncRemoteApi(
            onPush = {
                SyncPushResponse(
                    results = listOf(
                        SyncChangeResultDto(
                            id = "p-del",
                            status = "applied",
                            page = dto(id = "p-del", title = "", content = "", rev = 3, seq = 20, purged = true),
                        )
                    ),
                    cursor = 20L,
                )
            },
            onPull = { _, _ ->
                SyncPullResponse(
                    pages = listOf(
                        dto(id = "p-remote-del", title = "", content = "", rev = 2, seq = 21, purged = true),
                    ),
                    cursor = 21L,
                    hasMore = false,
                )
            },
        )

        val engine = SyncEngine(store, api, meta)
        engine.syncNow()

        assertNull(store.pages["p-del"])
        assertNull(store.pages["p-remote-del"])
        assertEquals(21L, meta.cursorValue)
    }

    @Test
    fun topologicalSortPlacesParentsBeforeChildrenInPushBatch() = runTest {
        val child = localPage(id = "child", parentId = "parent", createdAt = "2026-12-01T09:00:00.000Z")
        val parent = localPage(id = "parent", parentId = null, createdAt = "2026-12-01T10:00:00.000Z")
        val store = FakePageSyncStore(listOf(child, parent))
        val meta = FakeSyncMetadataStore()

        val api = FakeSyncRemoteApi(
            onPush = { req ->
                SyncPushResponse(
                    results = req.changes.mapIndexed { idx, ch ->
                        SyncChangeResultDto(
                            id = ch.id,
                            status = "applied",
                            page = dto(id = ch.id, parentId = ch.parentId, rev = 1, seq = idx + 1),
                        )
                    },
                    cursor = 2L,
                )
            },
        )

        val engine = SyncEngine(store, api, meta)
        engine.syncNow()

        val sentIds = api.pushRequests.single().changes.map { it.id }
        assertEquals(listOf("parent", "child"), sentIds)
    }
}
