package com.openvibes.notessync.ui.screens.editor

import androidx.compose.ui.text.TextRange
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import com.openvibes.notessync.AppContainer
import com.openvibes.notessync.data.local.PageEntity
import com.openvibes.notessync.data.remote.ApiException
import com.openvibes.notessync.data.remote.SearchResultDto
import com.openvibes.notessync.data.repository.PageTreeHelper
import com.openvibes.notessync.markdown.BlockEditorOperations
import com.openvibes.notessync.markdown.BlockTargetType
import com.openvibes.notessync.markdown.CalloutType
import com.openvibes.notessync.markdown.EditorEditResult
import com.openvibes.notessync.markdown.MarkdownBlock
import com.openvibes.notessync.markdown.MarkdownParser
import com.openvibes.notessync.markdown.MarkdownSerializer
import com.openvibes.notessync.markdown.editableText
import com.openvibes.notessync.markdown.withId
import com.openvibes.notessync.util.ConflictTitleHelper
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

sealed class RelatedPagesState {
    data object Idle : RelatedPagesState()
    data object Loading : RelatedPagesState()
    data object LocalOnly : RelatedPagesState()
    data object Offline : RelatedPagesState()
    data class Unavailable(val message: String) : RelatedPagesState()
    data class Loaded(val items: List<SearchResultDto>) : RelatedPagesState()
}

data class EditorUiState(
    val isLoading: Boolean = true,
    val page: PageEntity? = null,
    val title: String = "",
    val blocks: List<MarkdownBlock> = listOf(MarkdownBlock.Paragraph(text = "")),
    val focusedBlockId: String? = null,
    val selections: Map<String, TextRange> = emptyMap(),
    val compositions: Map<String, TextRange?> = emptyMap(),
    val focusHandoff: FocusHandoff? = null,
    val breadcrumbs: List<PageEntity> = emptyList(),
    val subPages: List<PageEntity> = emptyList(),
    val allActivePages: List<PageEntity> = emptyList(),
    val isConflictCopy: Boolean = false,
    val relatedState: RelatedPagesState = RelatedPagesState.Idle,
) {
    fun toDocumentState(): EditorDocumentState = EditorDocumentState(
        blocks = blocks,
        focusedBlockId = focusedBlockId,
        selections = selections,
        compositions = compositions,
        focusHandoff = focusHandoff,
    )

    fun withDocumentState(doc: EditorDocumentState): EditorUiState = copy(
        blocks = doc.blocks,
        focusedBlockId = doc.focusedBlockId,
        selections = doc.selections,
        compositions = doc.compositions,
        focusHandoff = doc.focusHandoff,
    )

    val slashQuery: String?
        get() {
            val fid = focusedBlockId ?: return null
            val block = blocks.find { it.id == fid } as? MarkdownBlock.Paragraph ?: return null
            val cursor = selections[fid]?.start?.coerceIn(0, block.text.length) ?: block.text.length
            val prefix = block.text.substring(0, cursor)
            if (!prefix.startsWith("/")) return null
            val query = prefix.removePrefix("/")
            if (query.contains(' ') || query.contains('\n')) return null
            return query
        }
}

class EditorViewModel(
    private val pageId: String,
    private val container: AppContainer,
) : ViewModel() {

    private val _uiState = MutableStateFlow(EditorUiState())
    val uiState: StateFlow<EditorUiState> = _uiState.asStateFlow()

    private var lastSerializedFromEditor: String? = null
    private var lastTitleFromEditor: String? = null
    private var lastLoadedRev: Int = -1

    // Writes this editor has started that Room has not finished, and the highest local_version they
    // produced. combine() re-delivers the last page whenever the page list changes, so right after a
    // keystroke it can hand back the page as it was before the write. Such stale emissions must never
    // replace the blocks being edited (that re-created the focused text field and dropped keystrokes).
    private var pendingWrites = 0
    private var lastWrittenLocalVersion = -1
    private var relatedJob: Job? = null
    private var loadedRelatedForRev: Int? = null

    init {
        viewModelScope.launch {
            combine(
                container.pageRepository.observePage(pageId),
                container.pageRepository.observeActivePages(),
            ) { page, activePages ->
                page to activePages
            }.collect { (page, activePages) ->
                if (page == null) {
                    _uiState.update { it.copy(isLoading = false, page = null, allActivePages = activePages) }
                    return@collect
                }

                val activeMap = activePages.associateBy { it.id }
                val breadcrumbs = PageTreeHelper.breadcrumbsFor(page.id, activeMap)
                val subPages = activePages
                    .filter { it.parentId == page.id }
                    .sortedWith(PageTreeHelper.PAGE_ORDER_COMPARATOR)

                val isInitialLoad = _uiState.value.isLoading
                val staleEmission = pendingWrites > 0 || page.localVersion < lastWrittenLocalVersion
                // Only a real change of title or content from elsewhere (sync pull, MCP) re-parses the
                // page; a new rev from our own push leaves the editor alone.
                val externalUpdate = !isInitialLoad &&
                    !staleEmission &&
                    !page.dirty &&
                    (page.content != lastSerializedFromEditor || page.title != lastTitleFromEditor)
                if (!staleEmission) lastLoadedRev = page.rev

                if (isInitialLoad || externalUpdate) {
                    val parsedBlocks = reuseBlockIds(
                        previous = if (isInitialLoad) emptyList() else _uiState.value.blocks,
                        parsed = MarkdownParser.parse(page.content).ifEmpty {
                            listOf(MarkdownBlock.Paragraph(text = ""))
                        },
                    )
                    lastSerializedFromEditor = page.content
                    lastTitleFromEditor = page.title
                    lastLoadedRev = page.rev

                    _uiState.update {
                        it.copy(
                            isLoading = false,
                            page = page,
                            title = page.title,
                            blocks = parsedBlocks,
                            breadcrumbs = breadcrumbs,
                            subPages = subPages,
                            allActivePages = activePages,
                            isConflictCopy = ConflictTitleHelper.isConflictCopy(page.title),
                        )
                    }
                } else {
                    _uiState.update {
                        it.copy(
                            page = page,
                            breadcrumbs = breadcrumbs,
                            subPages = subPages,
                            allActivePages = activePages,
                            isConflictCopy = ConflictTitleHelper.isConflictCopy(page.title),
                        )
                    }
                }

                if (page.rev == 0) {
                    _uiState.update { it.copy(relatedState = RelatedPagesState.LocalOnly) }
                } else if (loadedRelatedForRev != page.rev) {
                    loadedRelatedForRev = page.rev
                    loadRelatedPages()
                }
            }
        }
    }

    fun refreshRelatedPages() {
        loadRelatedPages()
    }

    private fun loadRelatedPages() {
        val currentPage = _uiState.value.page ?: return
        if (currentPage.rev == 0) {
            _uiState.update { it.copy(relatedState = RelatedPagesState.LocalOnly) }
            return
        }
        relatedJob?.cancel()
        relatedJob = viewModelScope.launch {
            _uiState.update { it.copy(relatedState = RelatedPagesState.Loading) }
            try {
                val resp = container.apiClient.getRelatedPages(pageId, limit = 5)
                _uiState.update { it.copy(relatedState = RelatedPagesState.Loaded(resp.results)) }
            } catch (_: ApiException.NetworkError) {
                _uiState.update { it.copy(relatedState = RelatedPagesState.Offline) }
            } catch (e: ApiException.HttpError) {
                val msg = if (e.errorCode == "ai_unavailable") {
                    "Related pages unavailable (AI service offline)"
                } else {
                    e.message ?: "Unable to load related pages"
                }
                _uiState.update { it.copy(relatedState = RelatedPagesState.Unavailable(msg)) }
            } catch (e: Exception) {
                _uiState.update {
                    it.copy(relatedState = RelatedPagesState.Unavailable(e.message ?: "Unavailable"))
                }
            }
        }
    }

    fun onTitleChange(newTitle: String) {
        val trimmed = newTitle.take(500)
        _uiState.update { it.copy(title = trimmed, isConflictCopy = ConflictTitleHelper.isConflictCopy(trimmed)) }
        persistChanges(trimmed, _uiState.value.blocks)
    }

    fun onFocusBlock(blockId: String?, cursorAtEnd: Boolean = false) {
        _uiState.update { state ->
            state.withDocumentState(
                EditorStateMachine.onFocusBlock(
                    state = state.toDocumentState(),
                    blockId = blockId,
                    cursorAtEnd = cursorAtEnd,
                )
            )
        }
    }

    fun onFocusConfirmed(blockId: String) {
        _uiState.update { state ->
            state.withDocumentState(
                EditorStateMachine.onFocusConfirmed(
                    state = state.toDocumentState(),
                    blockId = blockId,
                )
            )
        }
    }

    fun onBlockValueChange(
        blockId: String,
        newText: String,
        newSelection: TextRange,
        newComposition: TextRange?,
    ) {
        var titleToPersist: String? = null
        var blocksToPersist: List<MarkdownBlock>? = null
        _uiState.update { state ->
            val out = EditorStateMachine.onBlockValueChange(
                state = state.toDocumentState(),
                blockId = blockId,
                newText = newText,
                newSelection = newSelection,
                newComposition = newComposition,
            )
            if (out.contentChanged) {
                titleToPersist = state.title
                blocksToPersist = out.state.blocks
            }
            state.withDocumentState(out.state)
        }
        val title = titleToPersist
        val blocks = blocksToPersist
        if (title != null && blocks != null) {
            persistChanges(title, blocks)
        }
    }

    fun onEnterKeyPressed(blockId: String) {
        var titleToPersist: String? = null
        var blocksToPersist: List<MarkdownBlock>? = null
        _uiState.update { state ->
            val out = EditorStateMachine.onEnterKeyPressed(state.toDocumentState(), blockId)
            if (out.contentChanged) {
                titleToPersist = state.title
                blocksToPersist = out.state.blocks
            }
            state.withDocumentState(out.state)
        }
        val title = titleToPersist
        val blocks = blocksToPersist
        if (title != null && blocks != null) {
            persistChanges(title, blocks)
        }
    }

    fun onBackspaceAtStart(blockId: String): Boolean {
        var handled = false
        var titleToPersist: String? = null
        var blocksToPersist: List<MarkdownBlock>? = null
        _uiState.update { state ->
            val (out, didHandle) = EditorStateMachine.onBackspaceAtStart(state.toDocumentState(), blockId)
            handled = didHandle
            if (out.contentChanged) {
                titleToPersist = state.title
                blocksToPersist = out.state.blocks
            }
            state.withDocumentState(out.state)
        }
        val title = titleToPersist
        val blocks = blocksToPersist
        if (title != null && blocks != null) {
            persistChanges(title, blocks)
        }
        return handled
    }

    fun toggleTodo(blockId: String) {
        val updated = BlockEditorOperations.toggleTodo(_uiState.value.blocks, blockId)
        _uiState.update { it.copy(blocks = updated) }
        persistChanges(_uiState.value.title, updated)
    }

    fun indentFocused() {
        val fid = _uiState.value.focusedBlockId ?: return
        val updated = BlockEditorOperations.indentBlock(_uiState.value.blocks, fid)
        _uiState.update { it.copy(blocks = updated) }
        persistChanges(_uiState.value.title, updated)
    }

    fun outdentFocused() {
        val fid = _uiState.value.focusedBlockId ?: return
        val updated = BlockEditorOperations.outdentBlock(_uiState.value.blocks, fid)
        _uiState.update { it.copy(blocks = updated) }
        persistChanges(_uiState.value.title, updated)
    }

    fun convertFocusedBlock(target: BlockTargetType, clearSlashCommand: Boolean = false) {
        var titleToPersist: String? = null
        var blocksToPersist: List<MarkdownBlock>? = null
        _uiState.update { state ->
            val out = EditorStateMachine.convertFocusedBlock(
                state = state.toDocumentState(),
                target = target,
                clearSlashCommand = clearSlashCommand,
            )
            if (out.contentChanged) {
                titleToPersist = state.title
                blocksToPersist = out.state.blocks
            }
            state.withDocumentState(out.state)
        }
        val title = titleToPersist
        val blocks = blocksToPersist
        if (title != null && blocks != null) {
            persistChanges(title, blocks)
        }
    }

    fun convertFocusedToImage(alt: String, url: String) {
        var titleToPersist: String? = null
        var blocksToPersist: List<MarkdownBlock>? = null
        _uiState.update { state ->
            val out = EditorStateMachine.convertFocusedBlock(
                state = state.toDocumentState(),
                target = BlockTargetType.IMAGE,
                clearSlashCommand = true,
                imageUrl = url,
                imageAlt = alt,
            )
            if (out.contentChanged) {
                titleToPersist = state.title
                blocksToPersist = out.state.blocks
            }
            state.withDocumentState(out.state)
        }
        val title = titleToPersist
        val blocks = blocksToPersist
        if (title != null && blocks != null) {
            persistChanges(title, blocks)
        }
    }

    fun toggleFocusedTodoOrBullet() {
        val state = _uiState.value
        val fid = state.focusedBlockId ?: return
        val block = state.blocks.find { it.id == fid } ?: return
        val target = if (block is MarkdownBlock.TodoItem) {
            BlockTargetType.PARAGRAPH
        } else {
            BlockTargetType.TODO
        }
        convertFocusedBlock(target, clearSlashCommand = false)
    }

    fun wrapFocusedSelection(prefix: String, suffix: String = prefix) {
        val state = _uiState.value
        val fid = state.focusedBlockId ?: return
        val block = state.blocks.find { it.id == fid } ?: return
        val text = block.editableText() ?: return
        val sel = state.selections[fid] ?: TextRange(text.length)
        val start = sel.min.coerceIn(0, text.length)
        val end = sel.max.coerceIn(start, text.length)

        val newText = text.substring(0, start) + prefix + text.substring(start, end) + suffix + text.substring(end)
        val newCursor = if (start == end) {
            TextRange(start + prefix.length)
        } else {
            TextRange(start + prefix.length, end + prefix.length)
        }

        val updatedBlocks = BlockEditorOperations.updateBlockText(state.blocks, fid, newText)
        _uiState.update {
            it.copy(
                blocks = updatedBlocks,
                selections = it.selections + (fid to newCursor),
                compositions = it.compositions + (fid to null),
            )
        }
        persistChanges(state.title, updatedBlocks)
    }

    fun insertLinkInFocused(label: String, url: String) {
        val state = _uiState.value
        val fid = state.focusedBlockId ?: state.blocks.lastOrNull()?.id ?: return
        val block = state.blocks.find { it.id == fid } ?: return
        val text = block.editableText() ?: return
        val sel = state.selections[fid] ?: TextRange(text.length)
        val start = sel.min.coerceIn(0, text.length)
        val end = sel.max.coerceIn(start, text.length)

        val selectedText = text.substring(start, end)
        val effectiveLabel = label.ifBlank { selectedText.ifBlank { url } }
        val markdownLink = "[$effectiveLabel]($url)"
        val newText = text.substring(0, start) + markdownLink + text.substring(end)
        val newCursor = TextRange(start + markdownLink.length)

        val updatedBlocks = BlockEditorOperations.updateBlockText(state.blocks, fid, newText)
        _uiState.update {
            it.copy(
                blocks = updatedBlocks,
                focusedBlockId = fid,
                selections = it.selections + (fid to newCursor),
                compositions = it.compositions + (fid to null),
            )
        }
        persistChanges(state.title, updatedBlocks)
    }

    fun triggerSlashOnFocused() {
        val state = _uiState.value
        val fid = state.focusedBlockId ?: state.blocks.lastOrNull()?.id ?: return
        val block = state.blocks.find { it.id == fid } ?: return
        if (block is MarkdownBlock.Paragraph && block.text.isEmpty()) {
            val updated = BlockEditorOperations.updateBlockText(state.blocks, fid, "/")
            _uiState.update {
                it.copy(
                    blocks = updated,
                    focusedBlockId = fid,
                    selections = it.selections + (fid to TextRange(1)),
                )
            }
        } else {
            val inserted = MarkdownBlock.Paragraph(text = "/")
            val res = BlockEditorOperations.insertBlocksAfter(state.blocks, fid, listOf(inserted))
            applyEditorResult(res)
        }
    }

    fun appendOrFocusTrailingParagraph() {
        val state = _uiState.value
        val last = state.blocks.lastOrNull()
        if (last is MarkdownBlock.Paragraph && last.text.isEmpty()) {
            onFocusBlock(last.id, cursorAtEnd = true)
            return
        }
        val newPara = MarkdownBlock.Paragraph(text = "")
        val res = BlockEditorOperations.insertBlocksAfter(state.blocks, last?.id, listOf(newPara))
        applyEditorResult(res)
    }

    fun updateCodeLanguage(blockId: String, language: String) {
        val updated = _uiState.value.blocks.map { block ->
            if (block is MarkdownBlock.Code && block.id == blockId) {
                block.copy(language = language.trim())
            } else {
                block
            }
        }
        _uiState.update { it.copy(blocks = updated) }
        persistChanges(_uiState.value.title, updated)
    }

    fun updateCalloutType(blockId: String, type: CalloutType) {
        val updated = _uiState.value.blocks.map { block ->
            if (block is MarkdownBlock.Callout && block.id == blockId) {
                block.copy(type = type)
            } else {
                block
            }
        }
        _uiState.update { it.copy(blocks = updated) }
        persistChanges(_uiState.value.title, updated)
    }

    fun updateImageBlock(blockId: String, alt: String, url: String) {
        val updated = _uiState.value.blocks.map { block ->
            if (block is MarkdownBlock.Image && block.id == blockId) {
                block.copy(alt = alt, url = url)
            } else {
                block
            }
        }
        _uiState.update { it.copy(blocks = updated) }
        persistChanges(_uiState.value.title, updated)
    }

    fun removeBlock(blockId: String) {
        val res = BlockEditorOperations.removeBlock(_uiState.value.blocks, blockId)
        applyEditorResult(res)
    }

    fun selectedTextOrWholePage(): Pair<String, Boolean> {
        val state = _uiState.value
        val fid = state.focusedBlockId
        if (fid != null) {
            val block = state.blocks.find { it.id == fid }
            val text = block?.editableText()
            val sel = state.selections[fid]
            if (text != null && sel != null && !sel.collapsed) {
                val start = sel.min.coerceIn(0, text.length)
                val end = sel.max.coerceIn(start, text.length)
                val slice = text.substring(start, end)
                if (slice.isNotBlank()) return slice to true
            }
        }
        return MarkdownSerializer.serialize(state.blocks) to false
    }

    fun insertAiMarkdownBelow(markdown: String) {
        val parsed = MarkdownParser.parse(markdown).ifEmpty {
            listOf(MarkdownBlock.Paragraph(text = markdown.trim()))
        }
        val state = _uiState.value
        val res = BlockEditorOperations.insertBlocksAfter(state.blocks, state.focusedBlockId, parsed)
        applyEditorResult(res)
    }

    fun replaceWithAiMarkdown(markdown: String, hadSelection: Boolean) {
        val state = _uiState.value
        val fid = state.focusedBlockId
        if (hadSelection && fid != null) {
            val block = state.blocks.find { it.id == fid }
            val text = block?.editableText()
            val sel = state.selections[fid]
            if (text != null && sel != null && !sel.collapsed) {
                val start = sel.min.coerceIn(0, text.length)
                val end = sel.max.coerceIn(start, text.length)
                val cleanReplacement = markdown.trimEnd('\n')
                val replaced = text.substring(0, start) + cleanReplacement + text.substring(end)
                val updatedBlocks = BlockEditorOperations.updateBlockText(state.blocks, fid, replaced)
                val newCursor = TextRange(start + cleanReplacement.length)
                _uiState.update {
                    it.copy(
                        blocks = updatedBlocks,
                        selections = it.selections + (fid to newCursor),
                        compositions = it.compositions + (fid to null),
                    )
                }
                persistChanges(state.title, updatedBlocks)
                return
            }
        }

        val parsed = MarkdownParser.parse(markdown).ifEmpty {
            listOf(MarkdownBlock.Paragraph(text = markdown.trim()))
        }
        val firstId = parsed.first().id
        _uiState.update {
            it.copy(
                blocks = parsed,
                focusedBlockId = firstId,
                selections = mapOf(firstId to TextRange(0)),
            )
        }
        persistChanges(state.title, parsed)
    }

    suspend fun runAiTransform(action: String, text: String, instruction: String?): String =
        container.apiClient.transformAi(
            action = action,
            text = text,
            instruction = instruction,
            pageId = pageId,
        ).result

    fun setIcon(icon: String?) {
        viewModelScope.launch { container.pageRepository.setIcon(pageId, icon) }
    }

    fun toggleFavorite() {
        viewModelScope.launch { container.pageRepository.toggleFavorite(pageId) }
    }

    fun movePage(newParentId: String?) {
        viewModelScope.launch { container.pageRepository.movePage(pageId, newParentId) }
    }

    fun resolveConflictCopy() {
        viewModelScope.launch {
            container.pageRepository.resolveConflictSuffix(pageId)
            val resolved = ConflictTitleHelper.stripConflictSuffix(_uiState.value.title)
            _uiState.update { it.copy(title = resolved, isConflictCopy = false) }
        }
    }

    fun moveToTrash(onDone: () -> Unit) {
        viewModelScope.launch {
            container.pageRepository.moveToTrash(pageId)
            onDone()
        }
    }

    fun createSubPage(onCreated: (String) -> Unit) {
        viewModelScope.launch {
            val child = container.pageRepository.createPage(parentId = pageId)
            onCreated(child.id)
        }
    }

    fun exportMarkdown(): String = MarkdownSerializer.serialize(_uiState.value.blocks)

    private fun applyEditorResult(result: EditorEditResult) {
        _uiState.update { state ->
            state.withDocumentState(
                EditorStateMachine.applyEditResult(
                    state = state.toDocumentState(),
                    result = result,
                    fromBlockId = state.focusedBlockId,
                    preFromText = state.focusedBlockId?.let { id ->
                        state.blocks.find { it.id == id }?.editableText()
                    }.orEmpty(),
                )
            )
        }
        persistChanges(_uiState.value.title, result.blocks)
    }

    private fun persistChanges(title: String, blocks: List<MarkdownBlock>) {
        val serialized = MarkdownSerializer.serialize(blocks)
        lastSerializedFromEditor = serialized
        lastTitleFromEditor = title
        pendingWrites++
        viewModelScope.launch {
            try {
                val version = container.pageRepository.updateTitleAndContent(pageId, title, serialized)
                if (version != null && version > lastWrittenLocalVersion) lastWrittenLocalVersion = version
            } finally {
                pendingWrites--
            }
        }
    }

    /**
     * When a remote change re-parses the page, give each new block the id of the block that was at
     * the same position with the same kind, so the focused text field, its caret and the other
     * blocks' fields survive the update.
     */
    private fun reuseBlockIds(previous: List<MarkdownBlock>, parsed: List<MarkdownBlock>): List<MarkdownBlock> {
        if (previous.isEmpty()) return parsed
        return parsed.mapIndexed { index, block ->
            val old = previous.getOrNull(index)
            if (old != null && old::class == block::class) block.withId(old.id) else block
        }
    }

    class Factory(
        private val pageId: String,
        private val container: AppContainer,
    ) : ViewModelProvider.Factory {
        @Suppress("UNCHECKED_CAST")
        override fun <T : ViewModel> create(modelClass: Class<T>): T =
            EditorViewModel(pageId, container) as T
    }
}
