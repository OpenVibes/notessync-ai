package com.openvibes.notessync.ui.screens.ai

import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import com.openvibes.notessync.AppContainer
import com.openvibes.notessync.data.local.PageEntity
import com.openvibes.notessync.data.remote.ApiException
import com.openvibes.notessync.data.remote.AskSourceDto
import com.openvibes.notessync.util.TimeUtil
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class AiChatMessage(
    val id: String = TimeUtil.newUuid(),
    val isUser: Boolean,
    val text: String,
    val sources: List<AskSourceDto> = emptyList(),
    val model: String = "",
    val isError: Boolean = false,
)

data class AskAiUiState(
    val scopedPageId: String? = null,
    val scopedPageTitle: String? = null,
    val activePages: List<PageEntity> = emptyList(),
    val input: String = "",
    val isSending: Boolean = false,
    val isOffline: Boolean = false,
    val statusNotice: String? = null,
    val messages: List<AiChatMessage> = emptyList(),
)

class AskAiViewModel(
    initialPageId: String?,
    private val container: AppContainer,
) : ViewModel() {

    private val _uiState = MutableStateFlow(AskAiUiState(scopedPageId = initialPageId))
    val uiState: StateFlow<AskAiUiState> = _uiState.asStateFlow()

    init {
        viewModelScope.launch {
            container.pageRepository.observeActivePages().collect { pages ->
                _uiState.update { state ->
                    val scopedTitle = state.scopedPageId?.let { id ->
                        pages.find { it.id == id }?.title?.ifBlank { "Untitled" }
                    }
                    state.copy(
                        activePages = pages,
                        scopedPageTitle = scopedTitle,
                    )
                }
            }
        }
        checkAiAvailability()
    }

    fun checkAiAvailability() {
        viewModelScope.launch {
            try {
                val status = container.apiClient.getAiStatus()
                val ready = status.llm.ready
                _uiState.update {
                    it.copy(
                        isOffline = false,
                        statusNotice = if (!ready) "Server LLM is warming up or unavailable." else null,
                    )
                }
            } catch (_: ApiException.NetworkError) {
                _uiState.update {
                    it.copy(
                        isOffline = true,
                        statusNotice = "AI needs a connection to your NotesSync server.",
                    )
                }
            } catch (e: ApiException.HttpError) {
                _uiState.update {
                    it.copy(
                        isOffline = false,
                        statusNotice = if (e.errorCode == "ai_unavailable") {
                            "AI is unavailable on the server right now (Ollama offline)."
                        } else {
                            null
                        },
                    )
                }
            } catch (_: Exception) {
            }
        }
    }

    fun onInputChange(value: String) {
        _uiState.update { it.copy(input = value) }
    }

    fun setScope(pageId: String?) {
        _uiState.update { state ->
            val title = pageId?.let { id ->
                state.activePages.find { it.id == id }?.title?.ifBlank { "Untitled" }
            }
            state.copy(scopedPageId = pageId, scopedPageTitle = title)
        }
    }

    fun sendQuestion() {
        val state = _uiState.value
        val question = state.input.trim()
        if (question.isEmpty() || state.isSending) return

        val userMsg = AiChatMessage(isUser = true, text = question)
        _uiState.update {
            it.copy(
                input = "",
                isSending = true,
                statusNotice = null,
                messages = it.messages + userMsg,
            )
        }

        viewModelScope.launch {
            try {
                val resp = container.apiClient.askAi(
                    question = question,
                    pageId = _uiState.value.scopedPageId,
                    limit = 8,
                )
                val assistantMsg = AiChatMessage(
                    isUser = false,
                    text = resp.answer,
                    sources = resp.sources,
                    model = resp.model,
                )
                _uiState.update {
                    it.copy(
                        isSending = false,
                        isOffline = false,
                        messages = it.messages + assistantMsg,
                    )
                }
            } catch (_: ApiException.NetworkError) {
                val errMsg = AiChatMessage(
                    isUser = false,
                    text = "AI needs a connection. Reconnect to your server and try again.",
                    isError = true,
                )
                _uiState.update {
                    it.copy(
                        isSending = false,
                        isOffline = true,
                        statusNotice = "AI needs a connection to your NotesSync server.",
                        messages = it.messages + errMsg,
                    )
                }
            } catch (e: ApiException.HttpError) {
                val msg = if (e.errorCode == "ai_unavailable") {
                    "AI service is unavailable on the server right now (Ollama offline)."
                } else {
                    e.message ?: "AI request failed"
                }
                _uiState.update {
                    it.copy(
                        isSending = false,
                        messages = it.messages + AiChatMessage(isUser = false, text = msg, isError = true),
                    )
                }
            } catch (e: Exception) {
                _uiState.update {
                    it.copy(
                        isSending = false,
                        messages = it.messages + AiChatMessage(
                            isUser = false,
                            text = e.message ?: "Unable to ask AI",
                            isError = true,
                        ),
                    )
                }
            }
        }
    }

    class Factory(
        private val initialPageId: String?,
        private val container: AppContainer,
    ) : ViewModelProvider.Factory {
        @Suppress("UNCHECKED_CAST")
        override fun <T : ViewModel> create(modelClass: Class<T>): T =
            AskAiViewModel(initialPageId, container) as T
    }
}
