package com.nostrvault.ui.screens.relayriver

import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.HasDefaultViewModelProviderFactory
import androidx.lifecycle.ViewModelStore
import androidx.lifecycle.ViewModelStoreOwner
import androidx.lifecycle.viewmodel.compose.LocalViewModelStoreOwner
import com.nostrvault.relay.RelayDraft
import com.nostrvault.ui.screens.settings.RelayMatrixViewModel
import com.nostrvault.ui.screens.settings.RelaysPageModel
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.screens.settings.SlowAmber

/**
 * One add or remove from the river, through My Relays' own draft and Save
 * ([RelayMatrixViewModel.save]): there is no other way to write or sign a relay
 * list. Nothing is changed before the published lists have been looked up.
 */
@Stable
internal class RiverRelaySave(private val lists: RelayMatrixViewModel) {
    /** My Relays' question before a first list goes out; the next [run] answers it. */
    var question by mutableStateOf<String?>(null)
        private set
    /** Why the last [run] didn't go out. */
    var refused by mutableStateOf<String?>(null)
        private set
    /** How many lists are on their way; null when none. */
    internal var sent by mutableStateOf<Int?>(null)
        private set
    /** My Relays' Save has run: the change can't be tried again from here. */
    var ran by mutableStateOf(false)
        private set

    fun forgetQuestion() { question = null; refused = null }

    fun run(change: (RelayDraft.State) -> RelayDraft.State) {
        if (sent != null || ran) return
        val state = lists.draft.value ?: return
        if (lists.checking.value || RelaysPageModel.unchecked(state)) return
        refused = null
        val next = change(state)
        RelaysPageModel.saveProblem(next)?.let { refused = it; return }
        val asked = question != null
        val plan = RelayDraft.plan(next, ownRelay = "", ownInbox = "", confirmedNoList = asked)
        if (plan.confirmable && !asked) { question = RelaysPageModel.Words.noListConfirm(plan); return }
        lists.edit(change)
        lists.save(confirmedNoList = asked)
        // My Relays kept the edit unsaved: another account is active now, or its last Save is still with the signer.
        if (lists.draft.value?.let(RelayDraft::changeCount) != 0) {
            refused = lists.saveReport.value.joinToString("\n")
            return
        }
        ran = true
        sent = listOfNotNull(plan.relayListTags, plan.dmRelays).size
    }

    /** True once every list went out; a refusal is in [refused]. */
    internal fun settled(report: List<String>): Boolean {
        val waiting = sent ?: return false
        if (report.size < waiting) return false
        sent = null
        val failed = report.filter { " not saved: " in it }
        if (failed.isEmpty()) return true
        refused = (failed + RiverRelayEdit.Words.KEPT_HERE).joinToString("\n")
        return false
    }
}

@Composable
internal fun rememberRiverRelaySave(lists: RelayMatrixViewModel, onDone: () -> Unit): RiverRelaySave {
    val save = remember(lists) { RiverRelaySave(lists) }
    val report by lists.saveReport.collectAsState()
    val done by rememberUpdatedState(onDone)
    LaunchedEffect(save.sent, report) { if (save.settled(report)) done() }
    return save
}

/** My Relays' model for as long as [content] is up: new each time, for the account active now, as its page opens. */
@Composable
internal fun WithRelayLists(content: @Composable (RelayMatrixViewModel) -> Unit) {
    val parent = LocalViewModelStoreOwner.current ?: return
    val owner = remember(parent) { RelayListsOwner(parent) }
    DisposableEffect(owner) { onDispose { owner.viewModelStore.clear() } }
    content(hiltViewModel(owner))
}

/** Its own store, with the screen's way of making view models. */
private class RelayListsOwner(parent: ViewModelStoreOwner) :
    ViewModelStoreOwner, HasDefaultViewModelProviderFactory by (parent as HasDefaultViewModelProviderFactory) {
    override val viewModelStore = ViewModelStore()
}

/** "Checking your relays…", or that they couldn't be, with Check again. Draws nothing once they are known. */
@Composable
internal fun RelayListsState(lists: RelayMatrixViewModel, modifier: Modifier = Modifier) {
    val draft by lists.draft.collectAsState()
    val checking by lists.checking.collectAsState()
    when {
        checking || draft == null -> RiverEditLine(RiverRelayEdit.Words.CHECKING, SecondaryText, modifier)
        draft?.let(RelaysPageModel::unchecked) == true -> Row(verticalAlignment = Alignment.CenterVertically, modifier = modifier.fillMaxWidth()) {
            RiverEditLine(RiverRelayEdit.Words.UNCHECKED, SlowAmber, Modifier.weight(1f))
            TextButton(onClick = { lists.checkAgain(emptyList()) }) {
                Text(RelaysPageModel.Health.CHECK_AGAIN, color = LocalNostrVaultColors.current.primaryText)
            }
        }
    }
}

/** The published lists are in, so a change can be made. */
@Composable
internal fun RelayMatrixViewModel.isReady(): Boolean {
    val state by draft.collectAsState()
    val looking by checking.collectAsState()
    return !looking && state?.let { !RelaysPageModel.unchecked(it) } == true
}

/** A line under a field or a question, read out by TalkBack when it changes. */
@Composable
internal fun RiverEditLine(text: String, color: Color = PrimaryText, modifier: Modifier = Modifier) {
    Text(text, color = color, fontSize = 14.sp, modifier = modifier.padding(vertical = 4.dp).semantics { liveRegion = LiveRegionMode.Polite })
}
