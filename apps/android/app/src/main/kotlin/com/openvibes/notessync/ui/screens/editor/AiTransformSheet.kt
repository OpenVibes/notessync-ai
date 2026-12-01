package com.openvibes.notessync.ui.screens.editor

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.AutoAwesome
import androidx.compose.material.icons.outlined.CloudOff
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.unit.dp
import com.openvibes.notessync.data.remote.ApiException
import com.openvibes.notessync.ui.components.RichMarkdownView
import kotlinx.coroutines.launch

private data class AiTransformActionOption(
    val apiAction: String,
    val label: String,
)

private val AI_ACTIONS = listOf(
    AiTransformActionOption("summarize", "Summarize"),
    AiTransformActionOption("improve", "Improve"),
    AiTransformActionOption("fix_grammar", "Fix grammar"),
    AiTransformActionOption("shorter", "Shorter"),
    AiTransformActionOption("longer", "Longer"),
    AiTransformActionOption("continue", "Continue writing"),
    AiTransformActionOption("action_items", "Action items"),
    AiTransformActionOption("explain", "Explain"),
    AiTransformActionOption("translate", "Translate"),
    AiTransformActionOption("custom", "Custom"),
)

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun AiTransformSheet(
    sourceText: String,
    isSelection: Boolean,
    onRunTransform: suspend (action: String, text: String, instruction: String?) -> String,
    onInsertBelow: (String) -> Unit,
    onReplace: (String) -> Unit,
    onOpenPage: (String) -> Unit,
    onDismiss: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    val clipboard = LocalClipboardManager.current

    var selectedAction by remember { mutableStateOf("summarize") }
    var customInstruction by remember { mutableStateOf("") }
    var isLoading by remember { mutableStateOf(false) }
    var resultMarkdown by remember { mutableStateOf<String?>(null) }
    var errorState by remember { mutableStateOf<Pair<Boolean, String>?>(null) } // (isOffline, message)
    var copiedNotice by remember { mutableStateOf(false) }

    ModalBottomSheet(onDismissRequest = onDismiss) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp)
                .padding(bottom = 28.dp)
                .verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Icon(
                    Icons.Outlined.AutoAwesome,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.primary,
                )
                Column {
                    Text("AI Actions", style = MaterialTheme.typography.titleLarge)
                    Text(
                        text = if (isSelection) "Applying to selected text" else "Applying to entire page",
                        style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }

            if (sourceText.isBlank()) {
                Surface(
                    color = MaterialTheme.colorScheme.surfaceVariant,
                    shape = RoundedCornerShape(10.dp),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(
                        "Add some text to this page before running an AI action.",
                        style = MaterialTheme.typography.bodyMedium,
                        modifier = Modifier.padding(14.dp),
                    )
                }
            } else {
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    for (opt in AI_ACTIONS) {
                        FilterChip(
                            selected = selectedAction == opt.apiAction,
                            onClick = {
                                selectedAction = opt.apiAction
                                errorState = null
                            },
                            label = { Text(opt.label) },
                        )
                    }
                }

                if (selectedAction == "custom" || selectedAction == "translate") {
                    OutlinedTextField(
                        value = customInstruction,
                        onValueChange = { customInstruction = it },
                        label = {
                            Text(
                                if (selectedAction == "translate") {
                                    "Target language (e.g. Spanish, Japanese)"
                                } else {
                                    "Custom instruction"
                                }
                            )
                        },
                        modifier = Modifier.fillMaxWidth(),
                    )
                }

                Button(
                    enabled = !isLoading && (selectedAction != "custom" || customInstruction.isNotBlank()),
                    onClick = {
                        isLoading = true
                        errorState = null
                        copiedNotice = false
                        scope.launch {
                            try {
                                val res = onRunTransform(
                                    selectedAction,
                                    sourceText,
                                    customInstruction.trim().ifBlank { null },
                                )
                                resultMarkdown = res
                                isLoading = false
                            } catch (_: ApiException.NetworkError) {
                                isLoading = false
                                errorState = true to "AI needs a connection. Reconnect to your server and try again."
                            } catch (e: ApiException.HttpError) {
                                isLoading = false
                                val offlineLike = e.errorCode == "ai_unavailable"
                                val msg = if (offlineLike) {
                                    "AI service is unavailable on the server right now (Ollama offline)."
                                } else {
                                    e.message ?: "AI request failed"
                                }
                                errorState = offlineLike to msg
                            } catch (e: Exception) {
                                isLoading = false
                                errorState = false to (e.message ?: "AI request failed")
                            }
                        }
                    },
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    if (isLoading) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(18.dp),
                            strokeWidth = 2.dp,
                            color = MaterialTheme.colorScheme.onPrimary,
                        )
                    } else {
                        Text("Run AI action")
                    }
                }

                errorState?.let { (isOffline, msg) ->
                    Surface(
                        color = MaterialTheme.colorScheme.surfaceVariant,
                        shape = RoundedCornerShape(10.dp),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Row(
                            modifier = Modifier.padding(12.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            if (isOffline) {
                                Icon(
                                    Icons.Outlined.CloudOff,
                                    contentDescription = null,
                                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                            Text(msg, style = MaterialTheme.typography.bodyMedium)
                        }
                    }
                }

                resultMarkdown?.let { output ->
                    Surface(
                        color = MaterialTheme.colorScheme.surfaceContainer,
                        shape = RoundedCornerShape(10.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(max = 280.dp),
                    ) {
                        Column(
                            modifier = Modifier
                                .padding(14.dp)
                                .verticalScroll(rememberScrollState()),
                        ) {
                            RichMarkdownView(markdown = output, onOpenPage = onOpenPage)
                        }
                    }

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Button(
                            onClick = {
                                onInsertBelow(output)
                                onDismiss()
                            },
                            modifier = Modifier.weight(1f),
                        ) {
                            Text("Insert below")
                        }
                        OutlinedButton(
                            onClick = {
                                onReplace(output)
                                onDismiss()
                            },
                            modifier = Modifier.weight(1f),
                        ) {
                            Text("Replace")
                        }
                        OutlinedButton(
                            onClick = {
                                clipboard.setText(AnnotatedString(output))
                                copiedNotice = true
                            },
                        ) {
                            Icon(Icons.Outlined.ContentCopy, contentDescription = "Copy", modifier = Modifier.size(18.dp))
                        }
                    }
                    if (copiedNotice) {
                        Text(
                            "Copied result to clipboard.",
                            style = MaterialTheme.typography.labelMedium,
                            color = MaterialTheme.colorScheme.primary,
                        )
                    }
                }
            }

            Spacer(Modifier.height(4.dp))
        }
    }
}
