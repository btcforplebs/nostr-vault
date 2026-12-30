package com.nostrvault.ui.screens.relayriver

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.BottomSheetDefaults
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.relay.RelayMatrix
import com.nostrvault.relay.RelayMatrix.Job
import com.nostrvault.relay.desktopVaultWssURLs
import com.nostrvault.ui.screens.relayriver.RiverRelayEdit.Words
import com.nostrvault.ui.screens.settings.RelayMatrixViewModel
import com.nostrvault.ui.screens.settings.RelaysPageModel
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.OnAccent
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.WindowBackground

/**
 * The river's + and a card's Add: an address and what to use it for. Add saves
 * and publishes as My Relays does ([RiverRelaySave]). iOS `RiverAddSheet`.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun RiverAddSheet(
    /** Filled in from a card; empty from the +. */
    address: String,
    onAdded: (name: String) -> Unit,
    onDismiss: () -> Unit,
) {
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = WindowBackground,
        dragHandle = { BottomSheetDefaults.DragHandle(color = SecondaryText) },
    ) {
        WithRelayLists { AddForm(address, it, onAdded) }
    }
}

@Composable
private fun AddForm(address: String, lists: RelayMatrixViewModel, onAdded: (String) -> Unit) {
    val accent = LocalNostrVaultColors.current.primary
    var typed by rememberSaveable { mutableStateOf(address) }
    // Read and Post to start with, as a relay added in My Relays' grid.
    var picked by rememberSaveable { mutableStateOf(listOf(Job.READ.name, Job.WRITE.name)) }
    val state by lists.draft.collectAsState()
    val cfg by lists.config.collectAsState()
    val ready = lists.isReady()
    val save = rememberRiverRelaySave(lists) { onAdded(RelayMatrix.label(RiverRelayEdit.address(typed) ?: typed)) }
    val busy = save.sent != null || save.ran

    val problem = when {
        typed.isBlank() || busy -> null
        else -> state?.takeIf { ready }?.let {
            RiverRelayEdit.addProblem(typed, it, cfg.blockedRelays, cfg.desktopVaultWssURLs + cfg.ownHavenDMInboxURLs + cfg.macRelayWssURL)
        } ?: Words.PICK_ONE.takeIf { picked.isEmpty() }
    }

    Column(Modifier.fillMaxWidth().imePadding().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 28.dp)) {
        Text(Words.ADD_TITLE, color = PrimaryText, fontSize = 18.sp, fontWeight = FontWeight.Bold, modifier = Modifier.semantics { heading() })
        OutlinedTextField(
            value = typed,
            onValueChange = { typed = it; save.forgetQuestion() },
            enabled = !busy,
            label = { Text("Relay address") },
            placeholder = { Text(Words.PLACEHOLDER) },
            singleLine = true,
            keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false, keyboardType = KeyboardType.Uri),
            modifier = Modifier.fillMaxWidth().padding(top = 12.dp, bottom = 4.dp),
        )
        if (problem != null) RiverEditLine(problem, ErrorRed)
        RiverRelayEdit.JOBS.forEach { job ->
            JobSwitch(job, on = job.name in picked, enabled = !busy) { on ->
                picked = if (on) picked + job.name else picked - job.name
                save.forgetQuestion()
            }
        }
        Text(Words.ADD_FOOTER, color = SecondaryText, fontSize = 12.sp, modifier = Modifier.padding(top = 8.dp, bottom = 4.dp))
        RelayListsState(lists)
        save.question?.let { RiverEditLine(it) }
        save.refused?.let { RiverEditLine(it, ErrorRed) }
        Button(
            onClick = {
                val url = RiverRelayEdit.address(typed) ?: return@Button
                val jobs = RiverRelayEdit.JOBS.filterTo(LinkedHashSet()) { it.name in picked }
                save.run { RiverRelayEdit.adding(it, url, jobs) }
            },
            enabled = ready && !busy && typed.isNotBlank() && problem == null,
            colors = ButtonDefaults.buttonColors(containerColor = accent, contentColor = OnAccent),
            modifier = Modifier.fillMaxWidth().padding(top = 12.dp),
        ) {
            Text(
                when {
                    save.sent != null -> Words.SAVING
                    save.question != null -> RelaysPageModel.Words.PUBLISH
                    else -> RelaysPageModel.Words.ADD_BUTTON
                },
                fontWeight = FontWeight.SemiBold,
            )
        }
    }
}

/** The whole row flips it. */
@Composable
private fun JobSwitch(job: Job, on: Boolean, enabled: Boolean, onChange: (Boolean) -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth()
            .toggleable(value = on, enabled = enabled, role = Role.Switch, onValueChange = onChange)
            .padding(vertical = 8.dp),
    ) {
        Column(Modifier.weight(1f).padding(end = 12.dp)) {
            Text(Words.title(job), color = PrimaryText, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
            Text(Words.detail(job), color = SecondaryText, fontSize = 12.sp)
        }
        Switch(
            checked = on, onCheckedChange = null, enabled = enabled,
            colors = SwitchDefaults.colors(checkedThumbColor = OnAccent, checkedTrackColor = LocalNostrVaultColors.current.primary),
        )
    }
}
