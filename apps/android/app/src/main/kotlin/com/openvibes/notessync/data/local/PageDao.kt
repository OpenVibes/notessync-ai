package com.openvibes.notessync.data.local

import androidx.room.Dao
import androidx.room.Insert
import androidx.room.OnConflictStrategy
import androidx.room.Query
import kotlinx.coroutines.flow.Flow

@Dao
interface PageDao {

    @Query("SELECT * FROM pages WHERE purged = 0")
    fun observeAllNonPurged(): Flow<List<PageEntity>>

    @Query("SELECT * FROM pages WHERE id = :id AND purged = 0")
    fun observeById(id: String): Flow<PageEntity?>

    @Query("SELECT * FROM pages WHERE id = :id")
    suspend fun getById(id: String): PageEntity?

    @Query("SELECT * FROM pages WHERE purged = 0")
    suspend fun getAllNonPurged(): List<PageEntity>

    @Query("SELECT * FROM pages WHERE dirty = 1")
    suspend fun getDirtyPages(): List<PageEntity>

    @Query("SELECT COUNT(*) FROM pages WHERE dirty = 1")
    fun observeDirtyCount(): Flow<Int>

    @Query("SELECT COUNT(*) FROM pages WHERE dirty = 1")
    suspend fun countDirty(): Int

    @Query(
        "SELECT COUNT(*) FROM pages WHERE purged = 0 AND deleted_at IS NULL " +
            "AND (title LIKE '% (conflict copy)' OR title = '(conflict copy)')"
    )
    fun observeConflictCount(): Flow<Int>

    @Query(
        "SELECT COUNT(*) FROM pages WHERE purged = 0 AND deleted_at IS NULL " +
            "AND (title LIKE '% (conflict copy)' OR title = '(conflict copy)')"
    )
    suspend fun countConflicts(): Int

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsert(page: PageEntity)

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsertAll(pages: List<PageEntity>)

    @Query("DELETE FROM pages WHERE id = :id")
    suspend fun deleteById(id: String)

    @Query("DELETE FROM pages WHERE id IN (:ids)")
    suspend fun deleteByIds(ids: List<String>)

    @Query("DELETE FROM pages")
    suspend fun deleteAll()

    @Query(
        "SELECT pages.* FROM pages " +
            "JOIN pages_fts ON pages.rowid = pages_fts.rowid " +
            "WHERE pages_fts MATCH :ftsQuery AND pages.purged = 0 " +
            "ORDER BY pages.updated_at DESC LIMIT 40"
    )
    suspend fun searchFts(ftsQuery: String): List<PageEntity>

    @Query(
        "SELECT * FROM pages " +
            "WHERE purged = 0 AND (title LIKE :pattern OR content LIKE :pattern) " +
            "ORDER BY updated_at DESC LIMIT 40"
    )
    suspend fun searchLikeFallback(pattern: String): List<PageEntity>
}
