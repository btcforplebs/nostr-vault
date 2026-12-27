package com.nostrvault.ui.screens.settings

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.selection.toggleable
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.relay.RelayMatrix
import com.nostrvault.relay.WellKnownRelaysBridge
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.OnAccent
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Settings › Relays › Advanced › Check well-known relays for messages. For the whole device, off by default. The
 * engine keeps it, and this only ever shows what the engine says.
 */
@Composable
internal fun WellKnownRelaysSection() {
    val setting = remember { WellKnownRelaysSetting() }
    val scope = rememberCoroutineScope()
    val shown by setting.shown.collectAsState()
    LaunchedEffect(setting) { setting.follow() }
    WellKnownRelaysRow(shown) { on -> scope.launch { setting.change(on) } }
}

@Composable
internal fun WellKnownRelaysRow(shown: WellKnownRelaysSetting.Shown, onChange: (Boolean) -> Unit) {
    val state = shown.state
    Column(Modifier.fillMaxWidth()) {
        val toggle = if (state == null) Modifier else {
            Modifier.toggleable(state.on, enabled = !shown.saving, role = Role.Switch, onValueChange = onChange)
        }
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.fillMaxWidth().testTag("relays.wellKnown").then(toggle).padding(horizontal = 16.dp, vertical = 8.dp),
        ) {
            Text(WellKnownRelaysSetting.TITLE, color = PrimaryText, fontSize = 15.sp, modifier = Modifier.weight(1f).padding(end = 12.dp))
            // No switch until the engine can say: one that looks off would be a guess.
            if (state != null) {
                Switch(
                    checked = state.on, onCheckedChange = null, enabled = !shown.saving,
                    colors = SwitchDefaults.colors(checkedThumbColor = OnAccent, checkedTrackColor = LocalNostrVaultColors.current.primary),
                )
            }
        }
        if (state == null) RelaysNote(WellKnownRelaysSetting.NOT_READY, SecondaryText, 14.sp)
        if (shown.notSaved) RelaysNote(WellKnownRelaysSetting.NOT_SAVED, ErrorRed)
        if (state != null && state.relays.isNotEmpty()) {
            RelaysNote(state.relays.joinToString(", ") { RelayMatrix.label(it) }, PrimaryText)
        }
        RelaysNote(WellKnownRelaysSetting.EXPLAINED)
    }
}

/** What the row shows, and its two calls to the engine, one at a time. */
internal class WellKnownRelaysSetting(
    private val read: () -> WellKnownRelaysBridge.State? = WellKnownRelaysBridge::read,
    private val set: (Boolean) -> Boolean = WellKnownRelaysBridge::set,
    private val io: CoroutineDispatcher = Dispatchers.IO,
) {
    /** [state] is null while the engine can't say. */
    data class Shown(val state: WellKnownRelaysBridge.State? = null, val saving: Boolean = false, val notSaved: Boolean = false)

    private val _shown = MutableStateFlow(Shown())
    val shown: StateFlow<Shown> = _shown.asStateFlow()

    /** Asks until the engine is ready. */
    suspend fun follow() {
        while (true) {
            val now = ask()
            if (!_shown.value.saving) _shown.value = _shown.value.copy(state = now)
            if (now != null) return
            delay(RETRY_MS)
        }
    }

    /** Saves [on], then shows what the engine says, saved or not. */
    suspend fun change(on: Boolean) {
        if (_shown.value.saving || _shown.value.state == null) return
        _shown.value = _shown.value.copy(saving = true, notSaved = false)
        val saved = withContext(io) { set(on) }
        val now = ask()
        _shown.value = Shown(now, notSaved = !saved)
        if (now == null) follow()
    }

    private suspend fun ask() = withContext(io) { read() }?.takeIf { it.ready }

    companion object {
        private const val RETRY_MS = 1_000L
        const val TITLE = "Check well-known relays for messages"
        const val NOT_READY = "Available once your Vault has started."
        const val NOT_SAVED = "This change couldn't be saved. Try again."
        const val EXPLAINED = "When you open the app, Vault also looks for your messages on these relays. They can see that " +
            "this device checks messages for your account, but not what the messages say. Old-style messages show who wrote to whom."
    }
}
