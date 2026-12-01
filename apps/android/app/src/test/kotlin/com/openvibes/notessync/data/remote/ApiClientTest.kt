package com.openvibes.notessync.data.remote

import kotlinx.coroutines.async
import kotlinx.coroutines.test.runTest
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.util.concurrent.atomic.AtomicInteger

class ApiClientTest {

    private lateinit var server: MockWebServer

    private class FakeSessionAccessor(
        private var baseUrl: String,
        var accessToken: String?,
        var refreshToken: String?,
    ) : AuthSessionAccessor {
        var expiredCalled = false

        override suspend fun getBaseUrl(): String = baseUrl
        override suspend fun getAccessToken(): String? = accessToken
        override suspend fun getRefreshToken(): String? = refreshToken
        override suspend fun onTokensRefreshed(response: AuthResponse) {
            accessToken = response.accessToken
            refreshToken = response.refreshToken
        }

        override suspend fun onSessionExpired() {
            expiredCalled = true
        }
    }

    @Before
    fun setUp() {
        server = MockWebServer()
        server.start()
    }

    @After
    fun tearDown() {
        server.shutdown()
    }

    @Test
    fun refreshesTokenOnceOnTokenExpiredAndRetriesOriginalRequest() = runTest {
        val accessor = FakeSessionAccessor(
            baseUrl = server.url("/").toString().trimEnd('/'),
            accessToken = "old-access",
            refreshToken = "old-refresh",
        )
        val client = ApiClient(accessor)

        // 1. Original /me call returns 401 token_expired
        server.enqueue(
            MockResponse()
                .setResponseCode(401)
                .setBody("""{"error":{"code":"token_expired","message":"Token expired"}}""")
        )
        // 2. Refresh call succeeds with rotated tokens
        server.enqueue(
            MockResponse()
                .setResponseCode(200)
                .setBody(
                    """{
                        "user":{"id":"u1","username":"devtest_u","created_at":"2026-12-01T00:00:00.000Z"},
                        "access_token":"new-access",
                        "refresh_token":"new-refresh",
                        "expires_in":3600
                    }"""
                )
        )
        // 3. Retried /me call succeeds
        server.enqueue(
            MockResponse()
                .setResponseCode(200)
                .setBody("""{"user":{"id":"u1","username":"devtest_u","created_at":"2026-12-01T00:00:00.000Z"}}""")
        )

        val me = client.me()
        assertEquals("devtest_u", me.user.username)
        assertEquals("new-access", accessor.accessToken)
        assertEquals("new-refresh", accessor.refreshToken)

        val req1 = server.takeRequest()
        assertEquals("/api/v1/me", req1.path)
        assertEquals("Bearer old-access", req1.getHeader("Authorization"))

        val req2 = server.takeRequest()
        assertEquals("/api/v1/auth/refresh", req2.path)
        assertTrue(req2.body.readUtf8().contains("old-refresh"))

        val req3 = server.takeRequest()
        assertEquals("/api/v1/me", req3.path)
        assertEquals("Bearer new-access", req3.getHeader("Authorization"))
    }

    @Test
    fun concurrentExpiredRequestsRefreshOnlyOnce() = runTest {
        val accessor = FakeSessionAccessor(
            baseUrl = server.url("/").toString().trimEnd('/'),
            accessToken = "expired-jwt",
            refreshToken = "refresh-1",
        )
        val client = ApiClient(accessor)
        val refreshCount = AtomicInteger(0)

        server.dispatcher = object : okhttp3.mockwebserver.Dispatcher() {
            override fun dispatch(request: okhttp3.mockwebserver.RecordedRequest): MockResponse {
                return when (request.path) {
                    "/api/v1/auth/refresh" -> {
                        val n = refreshCount.incrementAndGet()
                        MockResponse()
                            .setResponseCode(200)
                            .setBody(
                                """{
                                    "user":{"id":"u1","username":"devtest_a","created_at":"2026-12-01T00:00:00.000Z"},
                                    "access_token":"fresh-jwt-$n",
                                    "refresh_token":"refresh-2",
                                    "expires_in":3600
                                }"""
                            )
                    }
                    "/api/v1/me" -> {
                        if (request.getHeader("Authorization") == "Bearer expired-jwt") {
                            MockResponse()
                                .setResponseCode(401)
                                .setBody("""{"error":{"code":"token_expired","message":"Expired"}}""")
                        } else {
                            MockResponse()
                                .setResponseCode(200)
                                .setBody("""{"user":{"id":"u1","username":"devtest_a","created_at":"2026-12-01T00:00:00.000Z"}}""")
                        }
                    }
                    else -> MockResponse().setResponseCode(404)
                }
            }
        }

        val r1 = async { client.me() }
        val r2 = async { client.me() }
        assertEquals("devtest_a", r1.await().user.username)
        assertEquals("devtest_a", r2.await().user.username)
        assertEquals(1, refreshCount.get())
    }

    @Test
    fun failedRefreshMarksSessionExpired() = runTest {
        val accessor = FakeSessionAccessor(
            baseUrl = server.url("/").toString().trimEnd('/'),
            accessToken = "expired-jwt",
            refreshToken = "bad-refresh",
        )
        val client = ApiClient(accessor)

        server.enqueue(
            MockResponse()
                .setResponseCode(401)
                .setBody("""{"error":{"code":"token_expired","message":"Expired"}}""")
        )
        server.enqueue(
            MockResponse()
                .setResponseCode(401)
                .setBody("""{"error":{"code":"unauthorized","message":"Invalid refresh token"}}""")
        )

        var caught: ApiException.Unauthorized? = null
        try {
            client.me()
        } catch (e: ApiException.Unauthorized) {
            caught = e
        }

        assertEquals("unauthorized", caught?.errorCode)
        assertTrue(accessor.expiredCalled)
    }

    @Test
    fun aiUnavailableReturnsTypedHttpError() = runTest {
        val accessor = FakeSessionAccessor(
            baseUrl = server.url("/").toString().trimEnd('/'),
            accessToken = "jwt",
            refreshToken = "ref",
        )
        val client = ApiClient(accessor)

        server.enqueue(
            MockResponse()
                .setResponseCode(503)
                .setBody("""{"error":{"code":"ai_unavailable","message":"Ollama is down"}}""")
        )

        var caught: ApiException.HttpError? = null
        try {
            client.askAi("Summarize notes")
        } catch (e: ApiException.HttpError) {
            caught = e
        }

        assertEquals(503, caught?.httpCode)
        assertEquals("ai_unavailable", caught?.errorCode)
    }
}
