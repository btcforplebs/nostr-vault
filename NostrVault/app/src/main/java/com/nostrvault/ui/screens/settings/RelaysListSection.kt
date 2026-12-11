package com.nostrvault.ui.screens.settings

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.relay.RelayMatrix
import com.nostrvault.relay.RelayStatusLine
import com.nostrvault.ui.screens.settings.RelaysPageModel.RelayList
import com.nostrvault.ui.screens.settings.RelaysPageModel.Words
import com.nostrvault.ui.theme.*

/**
 * One of Settings › Relays' three lists (plan §1): Where your posts go (Outbox), Where you read (Inbox), Where your
 * messages arrive (DM inbox). A relay in two or three lists shows in each. A row opens the relay's page; Remove takes
 * it out of this list only and leaves it struck through with Undo until Save. Twin of web `RelaysSimple.jsx`.
 */
internal fun LazyListScope.relayListSection(
    list: RelayList,
    entries: List<RelaysPageModel.Entry>,
    lineFor: (String) -> RelayStatusLine.Line,
    accent: Color,
    locked: Boolean,
    fixLocked: Boolean,
    warning: String?,
    onOpen: (String) -> Unit,
    onRemove: (String) -> Unit,
    onUndo: (String) -> Unit,
    onAdd: () -> Unit,
    onFix: (RelaysPageModel.Fix) -> Unit,
    onOpenFeedSettings: (() -> Unit)?,
) {
    item(key = "h-${list.name}") { RelaysSectionHeader(list.title, list.nostr) }
    if (entries.isEmpty()) {
        item(key = "none-${list.name}") {
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp)) {
                Text(Words.NONE, color = SecondaryText, fontSize = 15.sp, modifier = Modifier.weight(1f))
                OutlinedButton(onClick = { onFix(list.fix) }, enabled = !fixLocked) { Text(RelaysPageModel.Health.FIX, color = accent) }
            }
        }
    }
    items(entries, key = { "${list.name}-${it.key}" }) { e ->
        RelayListRow(e, if (e.removed) null else lineFor(e.url), list, accent, locked, { onOpen(e.url) }, { onRemove(e.key) }, { onUndo(e.key) })
    }
    item(key = "add-${list.name}") {
        TextButton(onClick = onAdd, enabled = !locked, modifier = Modifier.padding(horizontal = 4.dp)
            .semantics { contentDescription = "${Words.ADD}: ${list.title}" }) {
            Text("+  ${Words.ADD}", color = accent, fontSize = 15.sp)
        }
    }
    if (warning != null) item(key = "w-${list.name}") { RelaysNote(warning, SlowAmber) }
    item(key = "f-${list.name}") { RelaysNote(list.footer) }
    if (onOpenFeedSettings != null) {
        item(key = "feed-${list.name}") {
            Text(
                "${Words.MISSING_POSTS} ${Words.FEED_LINK}", color = accent, fontSize = 12.sp,
                modifier = Modifier.fillMaxWidth().clickable(onClick = onOpenFeedSettings).padding(horizontal = 16.dp, vertical = 6.dp),
            )
        }
    }
}

@Composable
private fun RelayListRow(
    e: RelaysPageModel.Entry,
    line: RelayStatusLine.Line?,
    list: RelayList,
    accent: Color,
    locked: Boolean,
    onOpen: () -> Unit,
    onRemove: () -> Unit,
    onUndo: () -> Unit,
) {
    val name = RelayMatrix.label(e.url)
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp, top = 4.dp, bottom = 4.dp),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.weight(1f).clickable(enabled = !e.removed, onClick = onOpen)
                .semantics { contentDescription = "$name, ${if (e.removed) "removed" else line?.text.orEmpty()}, opens relay page" }
                .padding(vertical = 4.dp),
        ) {
            RelayDot(line?.dot ?: RelayStatusLine.Dot.GREY)
            Column(Modifier.weight(1f).padding(start = 10.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        name, color = if (e.removed) TertiaryText else PrimaryText, fontSize = 15.sp, maxLines = 1,
                        overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false),
                        textDecoration = if (e.removed) TextDecoration.LineThrough else null,
                    )
                    if (RelayMatrix.isRecommended(e.url)) RecommendedTag(accent)
                    if (line?.signedIn == true) SignedInTag()
                }
                Text(
                    if (e.removed) "Removed" else line?.text.orEmpty(),
                    color = if (e.removed || line?.dot == RelayStatusLine.Dot.RED) ErrorRed else SecondaryText,
                    fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis,
                )
            }
            if (!e.removed) Icon(NostrVaultIcons.Navigate, contentDescription = null, tint = SecondaryText, modifier = Modifier.padding(start = 4.dp).size(20.dp))
        }
        if (e.removed) {
            TextButton(onClick = onUndo, enabled = !locked, modifier = Modifier.semantics { contentDescription = "${Words.UNDO}: $name" }) {
                Text(Words.UNDO, color = accent)
            }
        } else {
            TextButton(onClick = onRemove, enabled = !locked, modifier = Modifier.semantics { contentDescription = "${Words.REMOVE} $name from ${list.title.lowercase()}" }) {
                Text(Words.REMOVE, color = ErrorRed)
            }
        }
    }
}

/** A section heading with its Nostr word on the right, read after the heading ("Where your posts go, Outbox"). */
@Composable
internal fun RelaysSectionHeader(title: String, nostr: String? = null) {
    Row(
        verticalAlignment = Alignment.Bottom,
        modifier = Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 22.dp, bottom = 4.dp)
            .semantics(mergeDescendants = true) { heading() },
    ) {
        Text(title.uppercase(), color = SecondaryText, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, letterSpacing = 1.sp, modifier = Modifier.weight(1f))
        if (nostr != null) Text(nostr, color = TertiaryText, fontSize = 12.sp)
    }
}

@Composable
internal fun RelaysNote(text: String, color: Color = SecondaryText, size: TextUnit = 12.sp) {
    Text(text, color = color, fontSize = size, modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp))
}

/** Add a relay to one list. A public address joins it; one only this network reaches goes under Advanced, said so. */
@Composable
internal fun AddRelayToListDialog(list: RelayList, onAdd: (RelaysPageModel.Typed) -> Unit, onDismiss: () -> Unit) {
    var typed by remember { mutableStateOf("") }
    val parsed = RelaysPageModel.typed(typed)
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(Words.ADD) },
        text = {
            Column {
                OutlinedTextField(
                    value = typed, onValueChange = { typed = it },
                    placeholder = { Text("relay.example.com") }, singleLine = true,
                    label = { Text(list.title) },
                )
                Text(Words.ADD_FOOTER, color = SecondaryText, fontSize = 12.sp, modifier = Modifier.padding(top = 8.dp))
            }
        },
        confirmButton = {
            TextButton(enabled = parsed !is RelaysPageModel.Typed.Invalid, onClick = { onAdd(parsed); onDismiss() }) { Text(Words.ADD_BUTTON) }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}
