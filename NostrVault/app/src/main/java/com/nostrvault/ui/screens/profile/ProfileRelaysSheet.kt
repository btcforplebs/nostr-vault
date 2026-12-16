package com.nostrvault.ui.screens.profile

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.service.NostrService
import com.nostrvault.service.ProfileIndexers
import com.nostrvault.service.lookupAuthorRelayList
import com.nostrvault.ui.theme.*
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import javax.inject.Inject
import kotlin.coroutines.cancellation.CancellationException

/**
 * Profile ⋯ › Relays: the relays this person publishes to and reads from,
 * from their kind 10002. The held copy shows at once; a fresh one from the
 * indexers replaces it (Logen go 7be696c3, 2026-12-16). Apple twin: none yet.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun ProfileRelaysSheet(pubkey: String, name: String?, onDismiss: () -> Unit) {
    val model: ProfileRelaysViewModel = androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel(key = "relays:$pubkey")
    LaunchedEffect(pubkey) { model.load(pubkey) }
    val state by model.state.collectAsState()
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = sheetState, containerColor = Surface2) {
        Column(Modifier.fillMaxWidth().navigationBarsPadding().padding(horizontal = 24.dp).padding(bottom = 24.dp)) {
            Text("Relays", color = PrimaryText, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.align(Alignment.CenterHorizontally))
            Text(
                "Where ${name?.takeIf { it.isNotBlank() } ?: "this person"} publishes and reads, from their relay list.",
                color = SecondaryText, fontSize = 13.sp,
                modifier = Modifier.padding(top = 4.dp, bottom = 12.dp).align(Alignment.CenterHorizontally),
            )
            when {
                state.rows.isNotEmpty() -> LazyColumn(Modifier.heightIn(max = 480.dp)) {
                    items(state.rows, key = { it.url }) { RelayRowView(it) }
                }
                state.loading -> Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(vertical = 16.dp)) {
                    CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                    Text("Looking up their relays…", color = SecondaryText, fontSize = 14.sp, modifier = Modifier.padding(start = 12.dp))
                }
                else -> Text("No relay list found. Their posts and profile may only be on the relays that copied them.", color = SecondaryText, fontSize = 14.sp, modifier = Modifier.padding(vertical = 16.dp))
            }
            if (state.rows.isNotEmpty() && state.loading) {
                Text("Checking for a newer list…", color = TertiaryText, fontSize = 12.sp, modifier = Modifier.padding(top = 8.dp))
            }
        }
    }
}

@Composable
private fun RelayRowView(row: ProfileIndexers.RelayRow) {
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().padding(vertical = 10.dp)) {
        Icon(NostrVaultIcons.Relay, contentDescription = null, tint = SecondaryText, modifier = Modifier.size(18.dp))
        Text(
            row.url.removePrefix("wss://").removePrefix("ws://").trimEnd('/'),
            color = PrimaryText, fontSize = 15.sp, maxLines = 1, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f).padding(horizontal = 12.dp),
        )
        Text(relayJob(row), color = SecondaryText, fontSize = 12.sp)
    }
}

/** Settings › Relays' words: My posts = write (outbox), Mentions = read (inbox). */
internal fun relayJob(row: ProfileIndexers.RelayRow): String = when {
    row.write && row.read -> "Posts · Mentions"
    row.write -> "Posts"
    else -> "Mentions"
}

@HiltViewModel
class ProfileRelaysViewModel @Inject constructor(
    private val nostrService: NostrService,
) : ViewModel() {
    data class State(val rows: List<ProfileIndexers.RelayRow> = emptyList(), val loading: Boolean = true)

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()
    private var loadedFor: String? = null

    fun load(pubkey: String) {
        if (loadedFor == pubkey) return
        loadedFor = pubkey
        val held = ProfileIndexers.relayRows(
            nostrService.relayLists.value[pubkey].orEmpty(), nostrService.outboxRelays.value[pubkey].orEmpty())
        _state.value = State(held, loading = true)
        viewModelScope.launch {
            val fresh = try {
                nostrService.lookupAuthorRelayList(pubkey)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                null
            }
            val rows = fresh?.let { (read, write) -> ProfileIndexers.relayRows(read, write) } ?: held
            _state.value = State(rows, loading = false)
        }
    }
}
