package com.openvibes.notessync.data.local

import android.content.Context
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.longPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import com.openvibes.notessync.data.remote.AuthResponse
import com.openvibes.notessync.data.remote.AuthSessionAccessor
import com.openvibes.notessync.data.sync.SyncMetadataStore
import com.openvibes.notessync.util.TimeUtil
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map

private val Context.sessionDataStore: DataStore<Preferences> by preferencesDataStore(name = "notessync_session")

data class SessionState(
    val serverUrl: String = "",
    val userId: String? = null,
    val username: String? = null,
    val userCreatedAt: String? = null,
    val accessToken: String? = null,
    val refreshToken: String? = null,
    val deviceId: String = "",
    val cursor: Long = 0L,
    val lastSyncAt: String? = null,
    val authExpired: Boolean = false,
) {
    val isLoggedIn: Boolean
        get() = !userId.isNullOrBlank() && !refreshToken.isNullOrBlank()

    companion object {
        const val DEFAULT_SERVER_PLACEHOLDER = "http://your-server:8800"
    }
}

class SessionStore(
    private val context: Context,
    private val encryptor: TextEncryptor = AndroidKeystoreEncryptor(),
) : AuthSessionAccessor, SyncMetadataStore {

    private val dataStore get() = context.sessionDataStore

    val stateFlow: Flow<SessionState> = dataStore.data.map { prefs ->
        val rawAccess = prefs[KEY_ACCESS_TOKEN_ENC]?.let { encryptor.decrypt(it) }
        val rawRefresh = prefs[KEY_REFRESH_TOKEN_ENC]?.let { encryptor.decrypt(it) }
        val deviceId = prefs[KEY_DEVICE_ID] ?: ""
        SessionState(
            serverUrl = prefs[KEY_SERVER_URL]?.takeIf { it.isNotBlank() }.orEmpty(),
            userId = prefs[KEY_USER_ID],
            username = prefs[KEY_USERNAME],
            userCreatedAt = prefs[KEY_USER_CREATED_AT],
            accessToken = rawAccess,
            refreshToken = rawRefresh,
            deviceId = deviceId,
            cursor = prefs[KEY_CURSOR] ?: 0L,
            lastSyncAt = prefs[KEY_LAST_SYNC_AT],
            authExpired = prefs[KEY_AUTH_EXPIRED] ?: false,
        )
    }

    suspend fun currentState(): SessionState {
        ensureDeviceId()
        return stateFlow.first()
    }

    suspend fun ensureDeviceId(): String {
        val existing = dataStore.data.first()[KEY_DEVICE_ID]
        if (!existing.isNullOrBlank()) return existing
        val generated = TimeUtil.newUuid()
        dataStore.edit { prefs ->
            if (prefs[KEY_DEVICE_ID].isNullOrBlank()) {
                prefs[KEY_DEVICE_ID] = generated
            }
        }
        return dataStore.data.first()[KEY_DEVICE_ID] ?: generated
    }

    suspend fun setServerUrl(url: String) {
        val normalized = normalizeServerUrl(url)
        dataStore.edit { prefs ->
            prefs[KEY_SERVER_URL] = normalized
        }
    }

    suspend fun saveAuthSession(serverUrl: String, auth: AuthResponse) {
        val normalized = normalizeServerUrl(serverUrl)
        val encAccess = encryptor.encrypt(auth.accessToken)
        val encRefresh = encryptor.encrypt(auth.refreshToken)
        ensureDeviceId()
        dataStore.edit { prefs ->
            prefs[KEY_SERVER_URL] = normalized
            prefs[KEY_USER_ID] = auth.user.id
            prefs[KEY_USERNAME] = auth.user.username
            prefs[KEY_USER_CREATED_AT] = auth.user.createdAt
            prefs[KEY_ACCESS_TOKEN_ENC] = encAccess
            prefs[KEY_REFRESH_TOKEN_ENC] = encRefresh
            prefs[KEY_AUTH_EXPIRED] = false
        }
    }

    suspend fun clearSessionForLogout() {
        dataStore.edit { prefs ->
            prefs.remove(KEY_USER_ID)
            prefs.remove(KEY_USERNAME)
            prefs.remove(KEY_USER_CREATED_AT)
            prefs.remove(KEY_ACCESS_TOKEN_ENC)
            prefs.remove(KEY_REFRESH_TOKEN_ENC)
            prefs[KEY_CURSOR] = 0L
            prefs.remove(KEY_LAST_SYNC_AT)
            prefs[KEY_AUTH_EXPIRED] = false
        }
    }

    override suspend fun getBaseUrl(): String =
        normalizeServerUrl(currentState().serverUrl)

    override suspend fun getAccessToken(): String? = currentState().accessToken

    override suspend fun getRefreshToken(): String? = currentState().refreshToken

    override suspend fun onTokensRefreshed(response: AuthResponse) {
        val encAccess = encryptor.encrypt(response.accessToken)
        val encRefresh = encryptor.encrypt(response.refreshToken)
        dataStore.edit { prefs ->
            prefs[KEY_USER_ID] = response.user.id
            prefs[KEY_USERNAME] = response.user.username
            prefs[KEY_USER_CREATED_AT] = response.user.createdAt
            prefs[KEY_ACCESS_TOKEN_ENC] = encAccess
            prefs[KEY_REFRESH_TOKEN_ENC] = encRefresh
            prefs[KEY_AUTH_EXPIRED] = false
        }
    }

    override suspend fun onSessionExpired() {
        dataStore.edit { prefs ->
            prefs[KEY_AUTH_EXPIRED] = true
        }
    }

    override suspend fun hasCredentials(): Boolean {
        val state = currentState()
        return state.isLoggedIn && !state.authExpired
    }

    override suspend fun getDeviceId(): String = ensureDeviceId()

    override suspend fun getCursor(): Long = currentState().cursor

    override suspend fun setCursor(cursor: Long) {
        dataStore.edit { prefs ->
            prefs[KEY_CURSOR] = cursor
        }
    }

    override suspend fun setLastSyncAt(isoTimestamp: String) {
        dataStore.edit { prefs ->
            prefs[KEY_LAST_SYNC_AT] = isoTimestamp
        }
    }

    companion object {
        private val KEY_SERVER_URL = stringPreferencesKey("server_url")
        private val KEY_USER_ID = stringPreferencesKey("user_id")
        private val KEY_USERNAME = stringPreferencesKey("username")
        private val KEY_USER_CREATED_AT = stringPreferencesKey("user_created_at")
        private val KEY_ACCESS_TOKEN_ENC = stringPreferencesKey("access_token_enc")
        private val KEY_REFRESH_TOKEN_ENC = stringPreferencesKey("refresh_token_enc")
        private val KEY_DEVICE_ID = stringPreferencesKey("device_id")
        private val KEY_CURSOR = longPreferencesKey("sync_cursor")
        private val KEY_LAST_SYNC_AT = stringPreferencesKey("last_sync_at")
        private val KEY_AUTH_EXPIRED = booleanPreferencesKey("auth_expired")

        fun normalizeServerUrl(raw: String): String {
            val trimmed = raw.trim().trimEnd('/')
            if (trimmed.isEmpty()) return ""
            return if (trimmed.startsWith("http://") || trimmed.startsWith("https://")) {
                trimmed
            } else {
                "http://$trimmed"
            }
        }
    }
}
