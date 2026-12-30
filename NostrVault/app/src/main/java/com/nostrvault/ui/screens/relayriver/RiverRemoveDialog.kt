package com.nostrvault.ui.screens.relayriver

import androidx.compose.foundation.layout.Column
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import com.nostrvault.relay.RelayMatrix
import com.nostrvault.ui.screens.relayriver.RiverRelayEdit.Words
import com.nostrvault.ui.screens.settings.RelayMatrixViewModel
import com.nostrvault.ui.screens.settings.RelaysPageModel
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.SecondaryText

/**
 * A card's Remove: names what stops, then takes the relay out of all of the
 * account's lists, as My Relays' own Save does ([RiverRelaySave]). The last
 * relay of a kind stays, and it says why. iOS `RiverRemoveDialog`.
 */
@Composable
internal fun RiverRemoveDialog(
    /** The river's id for it ([RiverMap.key]). */
    id: String,
    /** People you follow post there: their posts can still come from it. */
    followed: Boolean,
    onRemoved: () -> Unit,
    onDismiss: () -> Unit,
) = WithRelayLists { lists -> Ask(id, followed, lists, onRemoved, onDismiss) }

@Composable
private fun Ask(id: String, followed: Boolean, lists: RelayMatrixViewModel, onRemoved: () -> Unit, onDismiss: () -> Unit) {
    val name = RelayMatrix.label(id)
    val state by lists.draft.collectAsState()
    val ready = lists.isReady()
    val save = rememberRiverRelaySave(lists, onRemoved)
    val now = state?.takeIf { ready && !save.ran }
    val problem = now?.let { RiverRelayEdit.removeProblem(it, id) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(Words.removeTitle(name)) },
        text = {
            Column {
                if (!save.ran) RelayListsState(lists)
                when {
                    problem != null -> RiverEditLine(problem)
                    now != null -> {
                        RiverEditLine(Words.stops(name, RiverRelayEdit.jobs(now, id)))
                        if (followed) RiverEditLine(Words.STILL_SEEN, SecondaryText)
                    }
                    save.sent != null -> RiverEditLine(Words.SAVING, SecondaryText)
                }
                save.question?.let { RiverEditLine(it) }
                save.refused?.let { RiverEditLine(it, ErrorRed) }
            }
        },
        confirmButton = {
            if (now != null && problem == null) TextButton(onClick = { save.run { RiverRelayEdit.removing(it, id) } }) {
                Text(if (save.question != null) RelaysPageModel.Words.PUBLISH else RiverAction.REMOVE.title, color = ErrorRed)
            }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text(if (problem != null || save.ran) "Close" else "Cancel") } },
    )
}
