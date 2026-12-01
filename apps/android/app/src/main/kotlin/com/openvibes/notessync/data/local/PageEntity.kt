package com.openvibes.notessync.data.local

import androidx.room.ColumnInfo
import androidx.room.Entity
import androidx.room.Fts4
import androidx.room.PrimaryKey

@Entity(tableName = "pages")
data class PageEntity(
    @PrimaryKey
    @ColumnInfo(name = "id")
    val id: String,
    @ColumnInfo(name = "parent_id", index = true)
    val parentId: String?,
    @ColumnInfo(name = "title")
    val title: String,
    @ColumnInfo(name = "icon")
    val icon: String?,
    @ColumnInfo(name = "content")
    val content: String,
    @ColumnInfo(name = "sort_order")
    val sortOrder: Double,
    @ColumnInfo(name = "is_favorite")
    val isFavorite: Boolean,
    @ColumnInfo(name = "created_at")
    val createdAt: String,
    @ColumnInfo(name = "updated_at")
    val updatedAt: String,
    @ColumnInfo(name = "deleted_at")
    val deletedAt: String?,
    @ColumnInfo(name = "purged")
    val purged: Boolean,
    @ColumnInfo(name = "rev")
    val rev: Int,
    @ColumnInfo(name = "seq")
    val seq: Int,
    @ColumnInfo(name = "base_rev")
    val baseRev: Int,
    @ColumnInfo(name = "dirty")
    val dirty: Boolean,
    @ColumnInfo(name = "local_version")
    val localVersion: Int,
    @ColumnInfo(name = "sync_error")
    val syncError: String?,
)

@Fts4(contentEntity = PageEntity::class)
@Entity(tableName = "pages_fts")
data class PageFtsEntity(
    @ColumnInfo(name = "title")
    val title: String,
    @ColumnInfo(name = "content")
    val content: String,
)

object FtsQuerySanitizer {
    private val TOKEN_REGEX = Regex("""[\p{L}\p{N}_]+""")

    fun toFtsMatchQuery(rawQuery: String): String? {
        val tokens = TOKEN_REGEX.findAll(rawQuery.trim())
            .map { it.value }
            .filter { it.isNotEmpty() }
            .take(12)
            .toList()
        if (tokens.isEmpty()) return null
        return tokens.joinToString(" ") { "\"$it\"*" }
    }
}
