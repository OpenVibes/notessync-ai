package com.openvibes.notessync.data.sync

import androidx.room.withTransaction
import com.openvibes.notessync.data.local.NotesDatabase
import com.openvibes.notessync.data.local.PageEntity

class RoomPageSyncStore(
    private val database: NotesDatabase,
) : PageSyncStore {
    private val dao = database.pageDao()

    override suspend fun <T> runInTransaction(block: suspend () -> T): T =
        database.withTransaction(block)

    override suspend fun getDirtyPages(): List<PageEntity> = dao.getDirtyPages()

    override suspend fun getById(id: String): PageEntity? = dao.getById(id)

    override suspend fun upsert(page: PageEntity) = dao.upsert(page)

    override suspend fun deleteById(id: String) = dao.deleteById(id)

    override suspend fun countDirty(): Int = dao.countDirty()

    override suspend fun countConflicts(): Int = dao.countConflicts()
}
