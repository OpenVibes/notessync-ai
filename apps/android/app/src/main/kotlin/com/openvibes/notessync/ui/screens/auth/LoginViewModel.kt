package com.openvibes.notessync.ui.screens.auth

import android.os.Build
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import com.openvibes.notessync.AppContainer
import com.openvibes.notessync.data.local.SessionState
import com.openvibes.notessync.data.local.SessionStore
import com.openvibes.notessync.data.remote.ApiException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class LoginUiState(
    val serverUrl: String = "",
    val username: String = "",
    val password: String = "",
    val isRegisterMode: Boolean = false,
    val isLoading: Boolean = false,
    val errorMessage: String? = null,
)

class LoginViewModel(
    private val container: AppContainer,
) : ViewModel() {

    private val _uiState = MutableStateFlow(LoginUiState())
    val uiState: StateFlow<LoginUiState> = _uiState.asStateFlow()

    init {
        viewModelScope.launch {
            val existing = container.sessionStore.currentState()
            _uiState.update { state ->
                state.copy(
                    serverUrl = existing.serverUrl,
                    username = existing.username.orEmpty(),
                )
            }
        }
    }

    fun onServerUrlChange(value: String) {
        _uiState.update { it.copy(serverUrl = value, errorMessage = null) }
    }

    fun onUsernameChange(value: String) {
        _uiState.update { it.copy(username = value, errorMessage = null) }
    }

    fun onPasswordChange(value: String) {
        _uiState.update { it.copy(password = value, errorMessage = null) }
    }

    fun onModeChange(isRegister: Boolean) {
        _uiState.update { it.copy(isRegisterMode = isRegister, errorMessage = null) }
    }

    fun submit(onAuthenticated: () -> Unit) {
        val current = _uiState.value
        val server = SessionStore.normalizeServerUrl(current.serverUrl)
        val username = current.username.trim().lowercase()
        val password = current.password

        if (server.isBlank() || server == SessionState.DEFAULT_SERVER_PLACEHOLDER) {
            _uiState.update { it.copy(errorMessage = "Enter your NotesSync server URL.") }
            return
        }
        if (username.length !in 3..32 || !USERNAME_REGEX.matches(username)) {
            _uiState.update { it.copy(errorMessage = "Username must be 3–32 chars (a-z, 0-9, _ . -).") }
            return
        }
        if (password.length < 8) {
            _uiState.update { it.copy(errorMessage = "Password must be at least 8 characters.") }
            return
        }

        _uiState.update { it.copy(isLoading = true, errorMessage = null) }
        val deviceName = Build.MODEL?.takeIf { it.isNotBlank() } ?: "Android"

        viewModelScope.launch {
            try {
                val auth = if (current.isRegisterMode) {
                    container.apiClient.register(server, username, password, deviceName)
                } else {
                    container.apiClient.login(server, username, password, deviceName)
                }
                container.sessionStore.saveAuthSession(server, auth)
                container.syncCoordinator.triggerSyncNow()
                _uiState.update { it.copy(isLoading = false, password = "") }
                onAuthenticated()
            } catch (e: ApiException) {
                _uiState.update { it.copy(isLoading = false, errorMessage = e.message) }
            } catch (e: Exception) {
                _uiState.update {
                    it.copy(isLoading = false, errorMessage = e.message ?: "Authentication failed.")
                }
            }
        }
    }

    class Factory(private val container: AppContainer) : ViewModelProvider.Factory {
        @Suppress("UNCHECKED_CAST")
        override fun <T : ViewModel> create(modelClass: Class<T>): T = LoginViewModel(container) as T
    }

    companion object {
        private val USERNAME_REGEX = Regex("^[a-z0-9_.-]{3,32}$")
    }
}
