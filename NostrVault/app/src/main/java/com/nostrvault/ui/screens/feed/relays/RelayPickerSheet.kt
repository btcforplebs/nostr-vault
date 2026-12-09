package com.nostrvault.ui.screens.feed.relays

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Checkbox
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.local.RelaysFeedRelays
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText

/**
 * The Relays feed's relay picker (plan §2b): "Your relays" from the
 * account's kind 10002, "Other relays" pasted on this device, a paste
 * field, up to [RelaysFeedRelays.MAX] ticked. Done saves and reloads the
 * feed; Cancel (or swiping it away) keeps the old set. iOS
 * `RelayPickerSheet`.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun RelayPickerSheet(
    saved: RelaysFeedRelays.Entry,
    listed: List<RelaysFeedRelays.Listed>,
    status: Map<String, RelaysFeedViewModel.RelayStatus>,
    onDone: (RelaysFeedRelays.Entry) -> Unit,
    onCancel: () -> Unit,
) {
    val colors = LocalNostrVaultColors.current
    var draft by remember(saved) { mutableStateOf(saved) }
    var paste by rememberSaveable { mutableStateOf("") }
    var pasteError by remember { mutableStateOf<String?>(null) }
    var full by remember { mutableStateOf(false) }
    val others = RelaysFeedRelays.others(draft, listed)

    fun toggle(url: String) {
        val next = RelaysFeedRelays.toggle(draft.selected, url)
        full = next == null
        if (next != null) draft = draft.copy(selected = next)
    }
    fun add() {
        val next = RelaysFeedRelays.add(draft, paste)
        if (next == null) {
            pasteError = RelaysFeedRelays.NOT_A_RELAY
            return
        }
        // Kept under Other relays, unticked, when the list is already full.
        full = RelaysFeedRelays.normalize(paste) !in next.selected
        draft = next
        paste = ""
        pasteError = null
    }

    ModalBottomSheet(
        onDismissRequest = onCancel,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
    ) {
        Column(Modifier.fillMaxWidth().navigationBarsPadding()) {
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().padding(horizontal = 8.dp)) {
                TextButton(onClick = onCancel, modifier = Modifier.heightIn(min = 48.dp)) { Text("Cancel", color = colors.primary) }
                Text(
                    "Relays",
                    color = PrimaryText,
                    fontSize = 17.sp,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.weight(1f),
                    textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                )
                TextButton(
                    onClick = { onDone(draft) },
                    enabled = draft.selected.isNotEmpty(),
                    modifier = Modifier.heightIn(min = 48.dp),
                ) { Text("Done", fontWeight = FontWeight.SemiBold) }
            }
            Column(
                Modifier
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = 16.dp, vertical = 8.dp),
            ) {
                Text(
                    if (full) "Up to ${RelaysFeedRelays.MAX} relays" else "${draft.selected.size} of ${RelaysFeedRelays.MAX} picked",
                    color = if (full) colors.primary else SecondaryText,
                    fontSize = 13.sp,
                    modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                )
                Text(
                    "Posts from this feed go only to the relays picked here.",
                    color = SecondaryText, fontSize = 13.sp, modifier = Modifier.padding(top = 2.dp),
                )
                SectionTitle("Your relays")
                if (listed.isEmpty()) {
                    Text("Your relay list is empty. Paste a relay below.", color = SecondaryText, fontSize = 13.sp)
                }
                listed.forEach { relay ->
                    val roles = when {
                        relay.read && relay.write -> "read and write"
                        relay.write -> "write"
                        else -> "read"
                    }
                    RelayRow(relay.url, roles, relay.url in draft.selected, status[relay.url], onToggle = { toggle(relay.url) })
                }
                if (others.isNotEmpty()) {
                    SectionTitle("Other relays")
                    others.forEach { url ->
                        RelayRow(url, null, url in draft.selected, status[url], onToggle = { toggle(url) },
                            onForget = if (url in draft.extra) ({ draft = RelaysFeedRelays.forget(draft, url) }) else null)
                    }
                }
                Spacer(Modifier.size(12.dp))
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(
                        value = paste,
                        onValueChange = { paste = it; pasteError = null },
                        label = { Text("Paste a relay address") },
                        placeholder = { Text("wss://…") },
                        singleLine = true,
                        isError = pasteError != null,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, imeAction = ImeAction.Done),
                        keyboardActions = KeyboardActions(onDone = { add() }),
                        modifier = Modifier.weight(1f),
                    )
                    TextButton(onClick = { add() }, enabled = paste.isNotBlank(), modifier = Modifier.heightIn(min = 48.dp)) {
                        Text("Add")
                    }
                }
                pasteError?.let {
                    Text(
                        it,
                        color = com.nostrvault.ui.theme.ErrorRed,
                        fontSize = 13.sp,
                        modifier = Modifier.padding(top = 4.dp).semantics { liveRegion = LiveRegionMode.Assertive },
                    )
                }
                Spacer(Modifier.size(24.dp))
            }
        }
    }
}

@Composable
private fun SectionTitle(text: String) {
    Text(
        text,
        color = SecondaryText,
        fontSize = 13.sp,
        fontWeight = FontWeight.SemiBold,
        modifier = Modifier.padding(top = 16.dp, bottom = 4.dp),
    )
}

/** One relay: a single toggle read out as "host, roles, selected", plus a reason when it failed. */
@Composable
private fun RelayRow(
    url: String,
    roles: String?,
    isOn: Boolean,
    status: RelaysFeedViewModel.RelayStatus?,
    onToggle: () -> Unit,
    onForget: (() -> Unit)? = null,
) {
    val host = RelaysFeedRelays.host(url)
    val problem = status?.label
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier
                .weight(1f)
                .heightIn(min = 48.dp)
                .toggleable(value = isOn, role = Role.Checkbox, onValueChange = { onToggle() })
                .clearAndSetSemantics {
                    contentDescription = listOfNotNull(host, roles, problem).joinToString(", ")
                    stateDescription = if (isOn) "Selected" else "Not selected"
                },
        ) {
            Checkbox(checked = isOn, onCheckedChange = null)
            Spacer(Modifier.width(8.dp))
            Column(Modifier.weight(1f)) {
                Text(host, color = PrimaryText, fontSize = 15.sp)
                val sub = listOfNotNull(roles, problem).joinToString(" · ")
                if (sub.isNotEmpty()) Text(sub, color = SecondaryText, fontSize = 12.sp)
            }
        }
        onForget?.let {
            IconButton(onClick = it) {
                Icon(NostrVaultIcons.Dismiss, contentDescription = "Forget $host", tint = SecondaryText)
            }
        }
    }
}
