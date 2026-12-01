package com.openvibes.notessync.data.remote

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

@Serializable
data class ApiErrorEnvelope(
    val error: ApiErrorBody,
)

@Serializable
data class ApiErrorBody(
    val code: String,
    val message: String,
)

@Serializable
data class HealthResponse(
    val status: String,
    val version: String,
    val db: Boolean = false,
    val ollama: Boolean = false,
)

@Serializable
data class RegisterRequest(
    val username: String,
    val password: String,
    @SerialName("device_name") val deviceName: String,
)

@Serializable
data class LoginRequest(
    val username: String,
    val password: String,
    @SerialName("device_name") val deviceName: String,
)

@Serializable
data class RefreshRequest(
    @SerialName("refresh_token") val refreshToken: String,
)

@Serializable
data class LogoutRequest(
    @SerialName("refresh_token") val refreshToken: String,
)

@Serializable
data class UserDto(
    val id: String,
    val username: String,
    @SerialName("created_at") val createdAt: String,
)

@Serializable
data class AuthResponse(
    val user: UserDto,
    @SerialName("access_token") val accessToken: String,
    @SerialName("refresh_token") val refreshToken: String,
    @SerialName("expires_in") val expiresIn: Int,
)

@Serializable
data class MeResponse(
    val user: UserDto,
)

@Serializable
data class CreateTokenRequest(
    val name: String,
)

@Serializable
data class CreateTokenResponse(
    val id: String,
    val name: String,
    val token: String,
    @SerialName("created_at") val createdAt: String,
)

@Serializable
data class ApiTokenDto(
    val id: String,
    val name: String,
    @SerialName("created_at") val createdAt: String,
    @SerialName("last_used_at") val lastUsedAt: String? = null,
)

@Serializable
data class TokenListResponse(
    val tokens: List<ApiTokenDto>,
)

@Serializable
data class PageDto(
    val id: String,
    @SerialName("parent_id") val parentId: String? = null,
    val title: String,
    val icon: String? = null,
    val content: String,
    @SerialName("sort_order") val sortOrder: Double,
    @SerialName("is_favorite") val isFavorite: Boolean,
    @SerialName("created_at") val createdAt: String,
    @SerialName("updated_at") val updatedAt: String,
    @SerialName("deleted_at") val deletedAt: String? = null,
    val purged: Boolean = false,
    val rev: Int,
    val seq: Int,
)

@Serializable
data class SyncChangeDto(
    val id: String,
    @SerialName("base_rev") val baseRev: Int,
    @SerialName("parent_id") val parentId: String? = null,
    val title: String,
    val icon: String? = null,
    val content: String,
    @SerialName("sort_order") val sortOrder: Double,
    @SerialName("is_favorite") val isFavorite: Boolean,
    @SerialName("created_at") val createdAt: String,
    @SerialName("updated_at") val updatedAt: String,
    @SerialName("deleted_at") val deletedAt: String? = null,
    val purged: Boolean = false,
)

@Serializable
data class SyncPushRequest(
    @SerialName("device_id") val deviceId: String,
    val changes: List<SyncChangeDto>,
)

@Serializable
data class SyncChangeResultDto(
    val id: String,
    val status: String, // "applied" | "merged" | "conflict" | "rejected"
    val page: PageDto? = null,
    @SerialName("conflict_copy") val conflictCopy: PageDto? = null,
    val error: String? = null,
)

@Serializable
data class SyncPushResponse(
    val results: List<SyncChangeResultDto>,
    val cursor: Long,
)

@Serializable
data class SyncPullResponse(
    val pages: List<PageDto>,
    val cursor: Long,
    @SerialName("has_more") val hasMore: Boolean,
)

@Serializable
data class SearchResultDto(
    @SerialName("page_id") val pageId: String,
    val title: String,
    val icon: String? = null,
    @SerialName("heading_path") val headingPath: List<String> = emptyList(),
    val snippet: String = "",
    val score: Double = 0.0,
    @SerialName("chunk_id") val chunkId: String? = null,
)

@Serializable
data class SearchResponse(
    val results: List<SearchResultDto>,
    val mode: String,
)

@Serializable
data class AskRequest(
    val question: String,
    @SerialName("page_id") val pageId: String? = null,
    val limit: Int = 8,
)

@Serializable
data class AskSourceDto(
    @SerialName("page_id") val pageId: String,
    val title: String,
    @SerialName("heading_path") val headingPath: List<String> = emptyList(),
    val snippet: String = "",
)

@Serializable
data class AskResponse(
    val answer: String,
    val sources: List<AskSourceDto> = emptyList(),
    val model: String = "",
)

@Serializable
data class TransformRequest(
    val action: String,
    val text: String,
    val instruction: String? = null,
    @SerialName("page_id") val pageId: String? = null,
)

@Serializable
data class TransformResponse(
    val result: String,
    val model: String = "",
)

@Serializable
data class RelatedResponse(
    val results: List<SearchResultDto>,
)

@Serializable
data class AiModelStatusDto(
    val model: String = "",
    val ready: Boolean = false,
)

@Serializable
data class AiIndexStatusDto(
    val pages: Int = 0,
    val chunks: Int = 0,
    val pending: Int = 0,
)

@Serializable
data class AiStatusResponse(
    val embeddings: AiModelStatusDto = AiModelStatusDto(),
    val llm: AiModelStatusDto = AiModelStatusDto(),
    val index: AiIndexStatusDto = AiIndexStatusDto(),
)
