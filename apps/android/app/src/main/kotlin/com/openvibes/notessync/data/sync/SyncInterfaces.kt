package com.openvibes.notessync.data.sync

import com.openvibes.notessync.data.local.PageEntity
import com.openvibes.notessync.data.remote.SyncPullResponse
import com.openvibes.notessync.data.remote.SyncPushRequest
import com.openvibes.notessync.data.remote.SyncPushResponse

interface PageSyncStore {
    suspend fun <T> runInTransaction(block: suspend () -> T): T
    suspend fun getDirtyPages(): List<PageEntity>
    suspend fun getById(id: String): PageEntity?
    suspend fun upsert(page: PageEntity)
    suspend fun deleteById(id: String)
    suspend fun countDirty(): Int
    suspend fun countConflicts(): Int
}

interface SyncRemoteApi {
    suspend fun push(request: SyncPushRequest): SyncPushResponse
    suspend fun pull(since: Long, limit: Int = 500): SyncPullResponse
}

interface SyncMetadataStore {
    suspend fun hasCredentials(): Boolean
    suspend fun getDeviceId(): String
    suspend fun getCursor(): Long
    suspend fun setCursor(cursor: Long)
    suspend fun setLastSyncAt(isoTimestamp: String)
}
