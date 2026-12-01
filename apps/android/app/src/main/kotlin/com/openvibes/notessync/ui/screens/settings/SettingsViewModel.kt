package com.openvibes.notessync.ui.screens.settings

import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import com.openvibes.notessync.AppContainer
import com.openvibes.notessync.data.local.SessionState
import com.openvibes.notessync.data.local.SessionStore
import com.openvibes.notessync.data.remote.ApiException
import com.openvibes.notessync.data.remote.ApiTokenDto
import com.openvibes.notessync.data.remote.HealthResponse
import com.openvibes.notessync.data.sync.SyncStatus
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class SettingsUiState(
    val serverUrlDraft: String = "",
    val savedServerUrl: String = "",
    val username: String = "",
    val deviceId: String = "",
    val lastSyncAt: String? = null,
    val syncStatus: SyncStatus = SyncStatus.Synced(null),
    val healthResult: HealthResponse? = null,
    val healthError: String? = null,
    val isTestingHealth: Boolean = false,
    val tokens: List<ApiTokenDto> = emptyList(),
    val tokensLoading: Boolean = false,
    val tokensOfflineMessage: String? = null,
    val newlyCreatedSecretToken: String? = null,
    val isCreatingToken: Boolean = false,
    val isLoggingOut: Boolean = false,
)

class SettingsViewModel(
    private val container: AppContainer,
) : ViewModel() {

    private val _uiState = MutableStateFlow(SettingsUiState())
    val uiState: StateFlow<SettingsUiState> = _uiState.asStateFlow()

    private var initializedUrl = false

    init {
        viewModelScope.launch {
            combine(
                container.sessionStore.stateFlow,
                container.syncEngine.status,
            ) { session, sync ->
                session to sync
            }.collect { (session, sync) ->
                _uiState.update { current ->
                    val draft = if (!initializedUrl) {
                        initializedUrl = true
                        session.serverUrl
                    } else {
                        current.serverUrlDraft
                    }
                    current.copy(
                        serverUrlDraft = draft,
                        savedServerUrl = session.serverUrl,
                        username = session.username.orEmpty(),
                        deviceId = session.deviceId,
                        lastSyncAt = session.lastSyncAt,
                        syncStatus = sync,
                    )
                }
            }
        }
        loadTokens()
    }

    fun onServerUrlDraftChange(value: String) {
        _uiState.update { it.copy(serverUrlDraft = value, healthResult = null, healthError = null) }
    }

    fun saveAndTestServerUrl() {
        val normalized = SessionStore.normalizeServerUrl(_uiState.value.serverUrlDraft)
        _uiState.update { it.copy(serverUrlDraft = normalized, isTestingHealth = true, healthError = null) }
        viewModelScope.launch {
            container.sessionStore.setServerUrl(normalized)
            try {
                val health = container.apiClient.health(normalized)
                _uiState.update { it.copy(isTestingHealth = false, healthResult = health, healthError = null) }
                loadTokens()
            } catch (e: Exception) {
                _uiState.update {
                    it.copy(
                        isTestingHealth = false,
                        healthResult = null,
                        healthError = e.message ?: "Unable to reach server",
                    )
                }
            }
        }
    }

    fun syncNow() {
        container.syncCoordinator.triggerSyncNow()
    }

    fun loadTokens() {
        viewModelScope.launch {
            _uiState.update { it.copy(tokensLoading = true, tokensOfflineMessage = null) }
            try {
                val resp = container.apiClient.listTokens()
                _uiState.update {
                    it.copy(tokensLoading = false, tokens = resp.tokens, tokensOfflineMessage = null)
                }
            } catch (_: ApiException.NetworkError) {
                _uiState.update {
                    it.copy(
                        tokensLoading = false,
                        tokensOfflineMessage = "Connect to the server to manage API tokens.",
                    )
                }
            } catch (e: Exception) {
                _uiState.update {
                    it.copy(
                        tokensLoading = false,
                        tokensOfflineMessage = e.message ?: "Unable to load tokens",
                    )
                }
            }
        }
    }

    fun createToken(name: String) {
        val trimmed = name.trim()
        if (trimmed.isEmpty()) return
        viewModelScope.launch {
            _uiState.update { it.copy(isCreatingToken = true, tokensOfflineMessage = null) }
            try {
                val created = container.apiClient.createToken(trimmed)
                _uiState.update {
                    it.copy(
                        isCreatingToken = false,
                        newlyCreatedSecretToken = created.token,
                    )
                }
                loadTokens()
            } catch (_: ApiException.NetworkError) {
                _uiState.update {
                    it.copy(
                        isCreatingToken = false,
                        tokensOfflineMessage = "Offline: cannot create API token right now.",
                    )
                }
            } catch (e: Exception) {
                _uiState.update {
                    it.copy(
                        isCreatingToken = false,
                        tokensOfflineMessage = e.message ?: "Failed to create token",
                    )
                }
            }
        }
    }

    fun revokeToken(tokenId: String) {
        viewModelScope.launch {
            try {
                container.apiClient.deleteToken(tokenId)
                _uiState.update { state ->
                    state.copy(tokens = state.tokens.filterNot { it.id == tokenId })
                }
            } catch (e: Exception) {
                _uiState.update {
                    it.copy(tokensOfflineMessage = e.message ?: "Unable to revoke token")
                }
            }
        }
    }

    fun mcpCommandSnippet(): String {
        val server = _uiState.value.savedServerUrl.ifBlank { SessionState.DEFAULT_SERVER_PLACEHOLDER }
        val token = _uiState.value.newlyCreatedSecretToken ?: "<token>"
        return "claude mcp add --transport http notessync $server/mcp --header \"Authorization: Bearer $token\""
    }

    fun logout(onLoggedOut: () -> Unit) {
        if (_uiState.value.isLoggingOut) return
        _uiState.update { it.copy(isLoggingOut = true) }
        viewModelScope.launch {
            container.apiClient.logout()
            container.pageRepository.clearAllLocalPages()
            container.sessionStore.clearSessionForLogout()
            _uiState.update { it.copy(isLoggingOut = false, newlyCreatedSecretToken = null) }
            onLoggedOut()
        }
    }

    class Factory(private val container: AppContainer) : ViewModelProvider.Factory {
        @Suppress("UNCHECKED_CAST")
        override fun <T : ViewModel> create(modelClass: Class<T>): T = SettingsViewModel(container) as T
    }
}
