package com.nostrvault.ui.screens.compose.meme

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.compose.SubcomposeAsyncImage
import com.nostrvault.data.gif.NostrBuildGifs
import com.nostrvault.ui.theme.Ink
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.SecondaryText
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/**
 * Pick what the meme is written on: Imgflip's top 100 templates (fetched once,
 * filtered on the device) or a GIF from the composer's nostr.build search,
 * which stays animated. iOS: MemePickerSheet.swift.
 */
@Composable
fun MemePickerScreen(onPick: (MemeTemplate) -> Unit, modifier: Modifier = Modifier) {
    val colors = LocalNostrVaultColors.current
    val scope = rememberCoroutineScope()
    // The GIF tab is the composer's own search: off when this build has no key.
    val offersGifs = NostrBuildGifs.isConfigured
    var gifScope by rememberSaveable { mutableStateOf(false) }
    var query by rememberSaveable { mutableStateOf("") }
    var templates by remember { mutableStateOf<List<MemeTemplate>>(emptyList()) }
    var templatesError by remember { mutableStateOf<String?>(null) }
    var loadingTemplates by remember { mutableStateOf(false) }
    var reload by remember { mutableIntStateOf(0) }
    var gifResults by remember { mutableStateOf<List<MemeTemplate>>(emptyList()) }
    var gifQuery by remember { mutableStateOf("") }
    var gifError by remember { mutableStateOf<String?>(null) }
    var gifJob by remember { mutableStateOf<Job?>(null) }
    val trimmed = query.trim()

    LaunchedEffect(reload) {
        if (templates.isNotEmpty()) return@LaunchedEffect
        loadingTemplates = true
        templatesError = null
        try {
            templates = ImgflipTemplates.top100()
        } catch (e: Exception) {
            templatesError = ImgflipTemplates.FAILED
        }
        loadingTemplates = false
    }

    fun searchGifs() {
        if (trimmed.isEmpty()) return
        gifJob?.cancel()
        gifQuery = trimmed
        gifError = null
        gifResults = emptyList()
        gifJob = scope.launch {
            try {
                gifResults = NostrBuildGifs.search(trimmed, 0).map(MemeTemplate::fromGif)
            } catch (e: Exception) {
                gifError = e.message ?: "Couldn't reach nostr.build"
            }
            gifJob = null
        }
    }

    Column(modifier.fillMaxSize()) {
        OutlinedTextField(
            value = query,
            onValueChange = { query = it },
            placeholder = { Text(if (gifScope) "Search GIFs, then press search" else "Filter the top 100 templates") },
            leadingIcon = { Icon(Icons.Filled.Search, null) },
            trailingIcon = {
                if (query.isNotEmpty()) IconButton(onClick = { query = "" }) { Icon(Icons.Filled.Close, "Clear search") }
            },
            singleLine = true,
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
            keyboardActions = KeyboardActions(onSearch = { if (gifScope) searchGifs() }),
            shape = RoundedCornerShape(24.dp),
            modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
        )
        if (offersGifs) {
            SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(horizontal = 16.dp).padding(bottom = 10.dp)) {
                listOf("Templates", "GIFs").forEachIndexed { i, label ->
                    SegmentedButton(
                        selected = gifScope == (i == 1),
                        onClick = {
                            gifScope = i == 1
                            if (gifScope && trimmed.isNotEmpty() && trimmed != gifQuery) searchGifs()
                        },
                        shape = SegmentedButtonDefaults.itemShape(i, 2),
                    ) { Text(label) }
                }
            }
        }
        Box(Modifier.weight(1f).fillMaxWidth()) {
            if (!gifScope) {
                when {
                    templatesError != null -> MemeMessage(templatesError!!) {
                        Button(onClick = { reload++ }) { Text("Try Again") }
                    }
                    loadingTemplates && templates.isEmpty() -> Spinner()
                    else -> {
                        val shown = ImgflipTemplates.filter(templates, trimmed)
                        if (shown.isEmpty() && templates.isNotEmpty()) {
                            MemeMessage("No template called \u201C$trimmed\u201D in the top 100. Try GIFs, or another word.")
                        } else {
                            TemplateGrid(shown, "Templates from Imgflip's top 100", onPick)
                        }
                    }
                }
            } else {
                when {
                    gifError != null -> MemeMessage(gifError!!)
                    gifJob != null && gifResults.isEmpty() -> Spinner()
                    gifResults.isEmpty() -> MemeMessage(
                        if (gifQuery.isEmpty()) "Search for a GIF. It stays animated, and you choose when each line of text shows."
                        else "No GIFs found for \u201C$gifQuery\u201D",
                    )
                    else -> TemplateGrid(gifResults, "GIFs from nostr.build", onPick)
                }
            }
        }
    }
}

@Composable
private fun Spinner() {
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        CircularProgressIndicator(color = LocalNostrVaultColors.current.primary)
    }
}

@Composable
private fun TemplateGrid(items: List<MemeTemplate>, credit: String, onPick: (MemeTemplate) -> Unit) {
    LazyVerticalGrid(
        columns = GridCells.Adaptive(104.dp),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
        modifier = Modifier.fillMaxSize().padding(horizontal = 16.dp),
    ) {
        items(items, key = { it.id }) { item -> TemplateCell(item) { onPick(item) } }
        item(span = { GridItemSpan(maxLineSpan) }) {
            Text(
                credit, color = SecondaryText, fontSize = 11.sp, textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth().padding(vertical = 14.dp),
            )
        }
    }
}

/** One picture: square, with its name under it. */
@Composable
private fun TemplateCell(template: MemeTemplate, onClick: () -> Unit) {
    Column(
        Modifier
            .clickable(role = Role.Button, onClick = onClick)
            .semantics(mergeDescendants = true) { contentDescription = template.name },
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        SubcomposeAsyncImage(
            model = template.thumbnailUrl,
            contentDescription = null,
            contentScale = ContentScale.Crop,
            loading = { Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp) } },
            modifier = Modifier
                .fillMaxWidth()
                .aspectRatio(1f)
                .clip(RoundedCornerShape(10.dp))
                .background(Ink.copy(alpha = 0.06f))
                .border(0.8.dp, Ink.copy(alpha = 0.12f), RoundedCornerShape(10.dp)),
        )
        Spacer(Modifier.height(6.dp))
        Text(
            template.name, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, maxLines = 2,
            overflow = TextOverflow.Ellipsis, textAlign = TextAlign.Center,
            modifier = Modifier.fillMaxWidth().heightIn(min = 28.dp),
        )
    }
}

/** A centred line of text and an optional button: loading failed, nothing found. */
@Composable
fun MemeMessage(text: String, action: (@Composable () -> Unit)? = null) {
    Column(
        Modifier.fillMaxSize().padding(32.dp),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(text, color = SecondaryText, fontSize = 14.sp, fontWeight = FontWeight.Medium, textAlign = TextAlign.Center)
        if (action != null) {
            Spacer(Modifier.height(14.dp))
            action()
        }
    }
}
