package com.openvibes.notessync.ui.screens.search

import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import com.openvibes.notessync.AppContainer
import com.openvibes.notessync.data.remote.ApiException
import com.openvibes.notessync.data.repository.PageTreeHelper
import com.openvibes.notessync.util.ConflictTitleHelper
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class SearchHitItem(
    val pageId: String,
    val title: String,
    val icon: String?,
    val headingPath: List<String>,
    val snippet: String,
    val isConflict: Boolean,
)

enum class SearchOriginMode {
    IDLE,
    HYBRID,
    KEYWORD,
    SEMANTIC,
    OFFLINE_FTS,
}

data class SearchUiState(
    val query: String = "",
    val includeTrash: Boolean = false,
    val isSearching: Boolean = false,
    val mode: SearchOriginMode = SearchOriginMode.IDLE,
    val fallbackReason: String? = null,
    val results: List<SearchHitItem> = emptyList(),
)

class SearchViewModel(
    private val container: AppContainer,
) : ViewModel() {

    private val _uiState = MutableStateFlow(SearchUiState())
    val uiState: StateFlow<SearchUiState> = _uiState.asStateFlow()

    private var searchJob: Job? = null

    fun onQueryChange(newQuery: String) {
        _uiState.update { it.copy(query = newQuery) }
        scheduleSearch()
    }

    fun onIncludeTrashChange(includeTrash: Boolean) {
        _uiState.update { it.copy(includeTrash = includeTrash) }
        scheduleSearch()
    }

    private fun scheduleSearch() {
        searchJob?.cancel()
        val query = _uiState.value.query.trim()
        val includeTrash = _uiState.value.includeTrash
        if (query.isEmpty()) {
            _uiState.update {
                it.copy(
                    isSearching = false,
                    mode = SearchOriginMode.IDLE,
                    fallbackReason = null,
                    results = emptyList(),
                )
            }
            return
        }

        searchJob = viewModelScope.launch {
            delay(250)
            _uiState.update { it.copy(isSearching = true, fallbackReason = null) }

            val session = container.sessionStore.currentState()
            if (session.isLoggedIn && !session.authExpired) {
                try {
                    val resp = container.apiClient.search(
                        query = query,
                        mode = "hybrid",
                        limit = 20,
                        includeTrash = includeTrash,
                    )
                    val hits = resp.results.map { dto ->
                        SearchHitItem(
                            pageId = dto.pageId,
                            title = dto.title,
                            icon = dto.icon,
                            headingPath = dto.headingPath,
                            snippet = dto.snippet,
                            isConflict = ConflictTitleHelper.isConflictCopy(dto.title),
                        )
                    }
                    val originMode = when (resp.mode.lowercase()) {
                        "keyword" -> SearchOriginMode.KEYWORD
                        "semantic" -> SearchOriginMode.SEMANTIC
                        else -> SearchOriginMode.HYBRID
                    }
                    _uiState.update {
                        it.copy(
                            isSearching = false,
                            mode = originMode,
                            fallbackReason = null,
                            results = hits,
                        )
                    }
                    return@launch
                } catch (_: ApiException.NetworkError) {
                    runLocalSearch(query, includeTrash, "Offline — showing local full-text search")
                    return@launch
                } catch (e: ApiException.HttpError) {
                    val reason = if (e.errorCode == "ai_unavailable") {
                        "Server AI search unavailable — showing local full-text search"
                    } else {
                        "Server search unavailable (${e.errorCode}) — showing local full-text search"
                    }
                    runLocalSearch(query, includeTrash, reason)
                    return@launch
                } catch (_: Exception) {
                    runLocalSearch(query, includeTrash, "Showing local full-text search")
                    return@launch
                }
            } else {
                runLocalSearch(query, includeTrash, "Offline — showing local full-text search")
            }
        }
    }

    private suspend fun runLocalSearch(query: String, includeTrash: Boolean, reason: String) {
        val localMatches = container.pageRepository.searchLocal(query, includeTrash = includeTrash)
        val hits = localMatches.map { page ->
            SearchHitItem(
                pageId = page.id,
                title = page.title,
                icon = page.icon,
                headingPath = emptyList(),
                snippet = PageTreeHelper.buildSnippet(page.content, query = query),
                isConflict = ConflictTitleHelper.isConflictCopy(page.title),
            )
        }
        _uiState.update {
            it.copy(
                isSearching = false,
                mode = SearchOriginMode.OFFLINE_FTS,
                fallbackReason = reason,
                results = hits,
            )
        }
    }

    class Factory(private val container: AppContainer) : ViewModelProvider.Factory {
        @Suppress("UNCHECKED_CAST")
        override fun <T : ViewModel> create(modelClass: Class<T>): T = SearchViewModel(container) as T
    }
}
