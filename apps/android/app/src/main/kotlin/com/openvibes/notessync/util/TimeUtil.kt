package com.openvibes.notessync.util

import java.time.Instant
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.time.temporal.ChronoUnit
import java.util.UUID

object TimeUtil {
    private val RFC3339_MS_FORMATTER: DateTimeFormatter =
        DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'")
            .withZone(ZoneOffset.UTC)

    private val SHORT_DATE_FORMATTER: DateTimeFormatter =
        DateTimeFormatter.ofPattern("MMM d, yyyy")
            .withZone(ZoneId.systemDefault())

    fun nowUtcMs(): String = RFC3339_MS_FORMATTER.format(Instant.now())

    fun formatUtcMs(instant: Instant): String = RFC3339_MS_FORMATTER.format(instant)

    fun parseInstant(raw: String?): Instant? {
        if (raw.isNullOrBlank()) return null
        return try {
            Instant.parse(raw.trim())
        } catch (_: Exception) {
            try {
                OffsetDateTime.parse(raw.trim()).toInstant()
            } catch (_: Exception) {
                null
            }
        }
    }

    fun formatRelativeTime(raw: String?, now: Instant = Instant.now()): String {
        val instant = parseInstant(raw) ?: return ""
        val minutes = ChronoUnit.MINUTES.between(instant, now)
        return when {
            minutes < 1 -> "just now"
            minutes < 60 -> "${minutes}m ago"
            minutes < 24 * 60 -> "${minutes / 60}h ago"
            minutes < 48 * 60 -> "yesterday"
            else -> SHORT_DATE_FORMATTER.format(instant)
        }
    }

    fun newUuid(): String = UUID.randomUUID().toString().lowercase()
}

object ConflictTitleHelper {
    private const val SUFFIX = " (conflict copy)"
    private const val EMPTY_CONFLICT = "(conflict copy)"

    fun isConflictCopy(title: String): Boolean =
        title.endsWith(SUFFIX) || title == EMPTY_CONFLICT

    fun stripConflictSuffix(title: String): String = when {
        title == EMPTY_CONFLICT -> ""
        title.endsWith(SUFFIX) -> title.removeSuffix(SUFFIX)
        else -> title
    }
}
