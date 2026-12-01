package com.openvibes.notessync.data.remote

import com.openvibes.notessync.data.sync.SyncRemoteApi
import kotlinx.coroutines.CancellableContinuation
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import okhttp3.Call
import okhttp3.Callback
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

interface AuthSessionAccessor {
    suspend fun getBaseUrl(): String
    suspend fun getAccessToken(): String?
    suspend fun getRefreshToken(): String?
    suspend fun onTokensRefreshed(response: AuthResponse)
    suspend fun onSessionExpired()
}

sealed class ApiException(message: String, cause: Throwable? = null) : Exception(message, cause) {
    class NetworkError(message: String, cause: Throwable? = null) : ApiException(message, cause)
    class Unauthorized(val errorCode: String, message: String) : ApiException(message)
    class HttpError(
        val httpCode: Int,
        val errorCode: String,
        message: String,
    ) : ApiException(message)
}

class ApiClient(
    private val sessionAccessor: AuthSessionAccessor,
    private val httpClient: OkHttpClient = defaultOkHttpClient(),
) : SyncRemoteApi {

    private val json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
        explicitNulls = true
    }

    private val refreshMutex = Mutex()
    private val mediaTypeJson = "application/json; charset=utf-8".toMediaType()

    suspend fun health(serverUrlOverride: String? = null): HealthResponse {
        val base = serverUrlOverride?.trim()?.trimEnd('/') ?: sessionAccessor.getBaseUrl()
        val url = buildUrl(base, "api", "v1", "health")
        return executeUnauthenticated("GET", url, body = null) { bodyStr ->
            json.decodeFromString(bodyStr)
        }
    }

    suspend fun register(
        serverUrl: String,
        username: String,
        password: String,
        deviceName: String,
    ): AuthResponse {
        val url = buildUrl(serverUrl, "api", "v1", "auth", "register")
        val payload = json.encodeToString(RegisterRequest(username, password, deviceName))
        return executeUnauthenticated("POST", url, payload.toRequestBody(mediaTypeJson)) { bodyStr ->
            json.decodeFromString(bodyStr)
        }
    }

    suspend fun login(
        serverUrl: String,
        username: String,
        password: String,
        deviceName: String,
    ): AuthResponse {
        val url = buildUrl(serverUrl, "api", "v1", "auth", "login")
        val payload = json.encodeToString(LoginRequest(username, password, deviceName))
        return executeUnauthenticated("POST", url, payload.toRequestBody(mediaTypeJson)) { bodyStr ->
            json.decodeFromString(bodyStr)
        }
    }

    suspend fun logout() {
        val refreshToken = sessionAccessor.getRefreshToken() ?: return
        val base = sessionAccessor.getBaseUrl()
        val url = try {
            buildUrl(base, "api", "v1", "auth", "logout")
        } catch (_: Exception) {
            return
        }
        val payload = json.encodeToString(LogoutRequest(refreshToken))
        try {
            executeAuthenticated("POST", url, payload.toRequestBody(mediaTypeJson)) { }
        } catch (_: Exception) {
            // Contract §5.2: clients treat any failure of logout as success.
        }
    }

    suspend fun me(): MeResponse {
        val url = buildUrl(sessionAccessor.getBaseUrl(), "api", "v1", "me")
        return executeAuthenticated("GET", url, body = null) { bodyStr ->
            json.decodeFromString(bodyStr)
        }
    }

    suspend fun listTokens(): TokenListResponse {
        val url = buildUrl(sessionAccessor.getBaseUrl(), "api", "v1", "tokens")
        return executeAuthenticated("GET", url, body = null) { bodyStr ->
            json.decodeFromString(bodyStr)
        }
    }

    suspend fun createToken(name: String): CreateTokenResponse {
        val url = buildUrl(sessionAccessor.getBaseUrl(), "api", "v1", "tokens")
        val payload = json.encodeToString(CreateTokenRequest(name))
        return executeAuthenticated("POST", url, payload.toRequestBody(mediaTypeJson)) { bodyStr ->
            json.decodeFromString(bodyStr)
        }
    }

    suspend fun deleteToken(tokenId: String) {
        val url = buildUrl(sessionAccessor.getBaseUrl(), "api", "v1", "tokens", tokenId)
        executeAuthenticated("DELETE", url, body = null) { }
    }

    override suspend fun push(request: SyncPushRequest): SyncPushResponse {
        val url = buildUrl(sessionAccessor.getBaseUrl(), "api", "v1", "sync", "push")
        val payload = json.encodeToString(request)
        return executeAuthenticated("POST", url, payload.toRequestBody(mediaTypeJson)) { bodyStr ->
            json.decodeFromString(bodyStr)
        }
    }

    override suspend fun pull(since: Long, limit: Int): SyncPullResponse {
        val base = sessionAccessor.getBaseUrl()
        val url = buildUrlBuilder(base, "api", "v1", "sync", "pull")
            .addQueryParameter("since", since.toString())
            .addQueryParameter("limit", limit.toString())
            .build()
        return executeAuthenticated("GET", url, body = null) { bodyStr ->
            json.decodeFromString(bodyStr)
        }
    }

    suspend fun search(
        query: String,
        mode: String = "hybrid",
        limit: Int = 20,
        includeTrash: Boolean = false,
    ): SearchResponse {
        val base = sessionAccessor.getBaseUrl()
        val url = buildUrlBuilder(base, "api", "v1", "search")
            .addQueryParameter("q", query)
            .addQueryParameter("mode", mode)
            .addQueryParameter("limit", limit.toString())
            .addQueryParameter("include_trash", includeTrash.toString())
            .build()
        return executeAuthenticated("GET", url, body = null) { bodyStr ->
            json.decodeFromString(bodyStr)
        }
    }

    suspend fun askAi(
        question: String,
        pageId: String? = null,
        limit: Int = 8,
    ): AskResponse {
        val url = buildUrl(sessionAccessor.getBaseUrl(), "api", "v1", "ai", "ask")
        val payload = json.encodeToString(AskRequest(question = question, pageId = pageId, limit = limit))
        return executeAuthenticated("POST", url, payload.toRequestBody(mediaTypeJson)) { bodyStr ->
            json.decodeFromString(bodyStr)
        }
    }

    suspend fun transformAi(
        action: String,
        text: String,
        instruction: String? = null,
        pageId: String? = null,
    ): TransformResponse {
        val url = buildUrl(sessionAccessor.getBaseUrl(), "api", "v1", "ai", "transform")
        val payload = json.encodeToString(
            TransformRequest(
                action = action,
                text = text,
                instruction = instruction,
                pageId = pageId,
            )
        )
        return executeAuthenticated("POST", url, payload.toRequestBody(mediaTypeJson)) { bodyStr ->
            json.decodeFromString(bodyStr)
        }
    }

    suspend fun getRelatedPages(pageId: String, limit: Int = 5): RelatedResponse {
        val base = sessionAccessor.getBaseUrl()
        val url = buildUrlBuilder(base, "api", "v1", "pages", pageId, "related")
            .addQueryParameter("limit", limit.toString())
            .build()
        return executeAuthenticated("GET", url, body = null) { bodyStr ->
            json.decodeFromString(bodyStr)
        }
    }

    suspend fun getAiStatus(): AiStatusResponse {
        val url = buildUrl(sessionAccessor.getBaseUrl(), "api", "v1", "ai", "status")
        return executeAuthenticated("GET", url, body = null) { bodyStr ->
            json.decodeFromString(bodyStr)
        }
    }

    private fun buildUrlBuilder(baseUrl: String, vararg segments: String): HttpUrl.Builder {
        val normalized = baseUrl.trim().trimEnd('/')
        val parsed = try {
            normalized.toHttpUrl()
        } catch (e: IllegalArgumentException) {
            throw ApiException.NetworkError("Invalid server URL: $baseUrl", e)
        }
        val builder = parsed.newBuilder()
        for (segment in segments) {
            builder.addPathSegment(segment)
        }
        return builder
    }

    private fun buildUrl(baseUrl: String, vararg segments: String): HttpUrl =
        buildUrlBuilder(baseUrl, *segments).build()

    private suspend fun <T> executeUnauthenticated(
        method: String,
        url: HttpUrl,
        body: RequestBody?,
        parser: (String) -> T,
    ): T {
        val request = Request.Builder()
            .url(url)
            .method(method, body)
            .header("Accept", "application/json")
            .build()
        val response = awaitCall(request)
        return handleResponse(response, parser)
    }

    private suspend fun <T> executeAuthenticated(
        method: String,
        url: HttpUrl,
        body: RequestBody?,
        parser: (String) -> T,
    ): T {
        val token = sessionAccessor.getAccessToken()
        if (token.isNullOrBlank()) {
            // Try refreshing once if a refresh token is present
            val refreshed = tryRefreshToken(failedAccessToken = null)
            val retryReq = Request.Builder()
                .url(url)
                .method(method, body)
                .header("Accept", "application/json")
                .header("Authorization", "Bearer $refreshed")
                .build()
            return handleResponse(awaitCall(retryReq), parser)
        }

        val firstReq = Request.Builder()
            .url(url)
            .method(method, body)
            .header("Accept", "application/json")
            .header("Authorization", "Bearer $token")
            .build()

        val firstResp = awaitCall(firstReq)
        val firstCode = firstResp.code
        val firstBodyStr = firstResp.use { it.body?.string().orEmpty() }

        if (firstCode in 200..299) {
            return parser(firstBodyStr)
        }

        val parsedErr = parseErrorBody(firstBodyStr)
        if (firstCode == 401 && parsedErr?.code == "token_expired") {
            val newAccessToken = tryRefreshToken(failedAccessToken = token)
            val retryReq = Request.Builder()
                .url(url)
                .method(method, body)
                .header("Accept", "application/json")
                .header("Authorization", "Bearer $newAccessToken")
                .build()
            val retryResp = awaitCall(retryReq)
            return handleResponse(retryResp, parser, markUnauthorizedAsExpired = true)
        }

        if (firstCode == 401) {
            sessionAccessor.onSessionExpired()
            throw ApiException.Unauthorized(
                errorCode = parsedErr?.code ?: "unauthorized",
                message = parsedErr?.message ?: "Authentication required.",
            )
        }

        throw ApiException.HttpError(
            httpCode = firstCode,
            errorCode = parsedErr?.code ?: "http_$firstCode",
            message = parsedErr?.message ?: "HTTP error $firstCode",
        )
    }

    private suspend fun tryRefreshToken(failedAccessToken: String?): String = refreshMutex.withLock {
        val currentAccess = sessionAccessor.getAccessToken()
        if (!currentAccess.isNullOrBlank() && currentAccess != failedAccessToken) {
            return@withLock currentAccess
        }

        val refreshToken = sessionAccessor.getRefreshToken()
        if (refreshToken.isNullOrBlank()) {
            sessionAccessor.onSessionExpired()
            throw ApiException.Unauthorized("unauthorized", "Missing refresh token. Please sign in again.")
        }

        val refreshUrl = buildUrl(sessionAccessor.getBaseUrl(), "api", "v1", "auth", "refresh")
        val payload = json.encodeToString(RefreshRequest(refreshToken))
        val request = Request.Builder()
            .url(refreshUrl)
            .post(payload.toRequestBody(mediaTypeJson))
            .header("Accept", "application/json")
            .build()

        val response = awaitCall(request)
        val code = response.code
        val bodyStr = response.use { it.body?.string().orEmpty() }
        if (code in 200..299) {
            val authResp = json.decodeFromString<AuthResponse>(bodyStr)
            sessionAccessor.onTokensRefreshed(authResp)
            return@withLock authResp.accessToken
        }

        val err = parseErrorBody(bodyStr)
        if (code == 401) {
            sessionAccessor.onSessionExpired()
            throw ApiException.Unauthorized(
                errorCode = err?.code ?: "unauthorized",
                message = err?.message ?: "Session expired. Please sign in again.",
            )
        }

        throw ApiException.HttpError(
            httpCode = code,
            errorCode = err?.code ?: "http_$code",
            message = err?.message ?: "Token refresh failed ($code).",
        )
    }

    private suspend fun <T> handleResponse(
        response: Response,
        parser: (String) -> T,
        markUnauthorizedAsExpired: Boolean = false,
    ): T {
        val code = response.code
        val bodyStr = response.use { it.body?.string().orEmpty() }
        if (code in 200..299) {
            return parser(bodyStr)
        }
        val err = parseErrorBody(bodyStr)
        if (code == 401) {
            if (markUnauthorizedAsExpired) {
                sessionAccessor.onSessionExpired()
            }
            throw ApiException.Unauthorized(
                errorCode = err?.code ?: "unauthorized",
                message = err?.message ?: "Authentication failed.",
            )
        }
        throw ApiException.HttpError(
            httpCode = code,
            errorCode = err?.code ?: "http_$code",
            message = err?.message ?: "Request failed ($code).",
        )
    }

    private fun parseErrorBody(body: String): ApiErrorBody? {
        if (body.isBlank()) return null
        return try {
            json.decodeFromString<ApiErrorEnvelope>(body).error
        } catch (_: Exception) {
            null
        }
    }

    private suspend fun awaitCall(request: Request): Response =
        suspendCancellableCoroutine { cont: CancellableContinuation<Response> ->
            val call = httpClient.newCall(request)
            cont.invokeOnCancellation { call.cancel() }
            call.enqueue(object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    if (cont.isActive) {
                        cont.resumeWithException(
                            ApiException.NetworkError(e.message ?: "Unable to reach server.", e)
                        )
                    }
                }

                override fun onResponse(call: Call, response: Response) {
                    if (cont.isActive) {
                        cont.resume(response)
                    } else {
                        response.close()
                    }
                }
            })
        }

    companion object {
        fun defaultOkHttpClient(): OkHttpClient = OkHttpClient.Builder()
            .connectTimeout(10, TimeUnit.SECONDS)
            .readTimeout(60, TimeUnit.SECONDS)
            .writeTimeout(30, TimeUnit.SECONDS)
            .build()
    }
}
