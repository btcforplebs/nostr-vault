package com.nostrvault.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.staggeredgrid.LazyVerticalStaggeredGrid
import androidx.compose.foundation.lazy.staggeredgrid.StaggeredGridCells
import androidx.compose.foundation.lazy.staggeredgrid.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.compose.AsyncImage
import com.nostrvault.data.gif.NostrBuildGif
import com.nostrvault.ui.theme.Ink
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.Surface1
import com.nostrvault.ui.theme.lightOr

/**
 * GIF picker backed by the official nostr.build GIF API. Search, tap a GIF,
 * and its nostr.build link goes into the note, or, with "Save to my Blossom"
 * on, the GIF is attached and uploaded to your own Blossom servers with the
 * note. Shows the required "GIFs from nostr.build" attribution, linked to
 * nostr.build (https://gifs.nostr.build/developers/reference). iOS: GifPickerSheet.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun GifPickerSheet(
    onPick: (NostrBuildGif) -> Unit,
    onDismiss: () -> Unit,
    saveToBlossom: Boolean,
    onSaveToBlossomChange: (Boolean) -> Unit,
) {
    val scope = rememberCoroutineScope()
    val ctx = LocalContext.current
    var query by remember { mutableStateOf("") }
    val search = remember { GifSearch(scope) }

    ModalBottomSheet(onDismissRequest = onDismiss, containerColor = lightOr(Surface1, Color(0xFF151518))) {
        Column(Modifier.fillMaxWidth().fillMaxHeight(0.85f).padding(horizontal = 12.dp)) {
            OutlinedTextField(
                value = query,
                onValueChange = { query = it },
                placeholder = { Text("Search GIFs, then press search") },
                leadingIcon = { Icon(Icons.Filled.Search, null) },
                singleLine = true,
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                keyboardActions = KeyboardActions(onSearch = { search.search(query) }),
                shape = RoundedCornerShape(12.dp),
                modifier = Modifier.fillMaxWidth(),
            )
            Row(Modifier.fillMaxWidth().padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(
                    text = "GIFs from nostr.build",
                    color = SecondaryText, fontSize = 12.sp, fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.padding(vertical = 8.dp)
                        .clickable { com.nostrvault.ui.components.NostrWebLinks.open(ctx, "https://nostr.build") },
                )
                Spacer(Modifier.weight(1f))
                // nostr.build GIFs are already hosted; this decides whether
                // picking one also copies it to your own Blossom servers.
                Text("Save to my media servers", fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.width(8.dp))
                Switch(checked = saveToBlossom, onCheckedChange = onSaveToBlossomChange)
            }
            when {
                search.error != null -> Text(search.error!!, color = SecondaryText, fontSize = 14.sp, modifier = Modifier.padding(16.dp))
                !search.loading && search.searched.isNotEmpty() && search.gifs.isEmpty() ->
                    Text("No GIFs found for “${search.searched}”", color = SecondaryText, fontSize = 14.sp, modifier = Modifier.padding(16.dp))
            }
            LazyVerticalStaggeredGrid(
                columns = StaggeredGridCells.Adaptive(140.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalItemSpacing = 6.dp,
                modifier = Modifier.weight(1f),
            ) {
                items(search.gifs, key = { it.id }) { gif ->
                    AsyncImage(
                        model = gif.previewUrl,
                        contentDescription = null,
                        contentScale = ContentScale.Crop,
                        modifier = Modifier
                            .fillMaxWidth()
                            .aspectRatio(gif.aspectRatio)
                            .clip(RoundedCornerShape(8.dp))
                            .background(Ink.copy(alpha = 0.06f))
                            .clickable { onPick(gif) }
                            .semantics { contentDescription = gif.title.ifBlank { "GIF from nostr.build" } },
                    )
                }
                if (search.gifs.isNotEmpty() && search.canShowMore) {
                    item {
                        TextButton(onClick = search::showMore, enabled = !search.loading) { Text("Show more GIFs") }
                    }
                }
            }
            if (search.loading) Box(Modifier.fillMaxWidth().padding(8.dp), contentAlignment = Alignment.Center) {
                CircularProgressIndicator(Modifier.size(24.dp))
            }
        }
    }
}
