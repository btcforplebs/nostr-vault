package com.nostrvault.ui.screens.settings

import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.relay.RelayDraft
import com.nostrvault.ui.screens.settings.RelaysPageModel.Words
import com.nostrvault.ui.theme.*

internal fun Int.changesLabel(): String = "$this change${if (this == 1) "" else "s"}"

/**
 * The Save bar's confirm (plan §1.1): one line for both lists, no kind numbers. "Publish your relays?" when Save
 * publishes; "Save on this device" when only device-only relays changed; a list the lookup didn't settle is kept on
 * this device and the sheet says so. Twin of web `RelaysPublishDialog` and Apple `RelaySaveSheet.swift`.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun RelaySaveSheet(plan: RelayDraft.Plan, accent: Color, onSave: () -> Unit, onDismiss: () -> Unit) {
    val publishes = plan.relayListTags != null || plan.dmRelays != null
    val held = plan.relayListHeld || plan.dmListHeld
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = Surface1,
    ) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp).padding(bottom = 28.dp)) {
            Text(if (publishes) Words.PUBLISH_TITLE else Words.DEVICE_TITLE, color = PrimaryText, fontSize = 18.sp, fontWeight = FontWeight.Bold)
            Text(
                if (publishes) Words.PUBLISH_BODY else Words.DEVICE_BODY,
                color = SecondaryText, fontSize = 14.sp, modifier = Modifier.padding(top = 8.dp),
            )
            if (held) Text(Words.HELD, color = SlowAmber, fontSize = 13.sp, modifier = Modifier.padding(top = 8.dp))
            Button(
                onClick = onSave,
                colors = ButtonDefaults.buttonColors(containerColor = accent, contentColor = OnAccent),
                modifier = Modifier.fillMaxWidth().padding(top = 20.dp),
            ) { Text(if (publishes) Words.PUBLISH else Words.DEVICE_TITLE, fontWeight = FontWeight.SemiBold) }
            TextButton(onClick = onDismiss, modifier = Modifier.fillMaxWidth()) { Text(Words.KEEP_EDITING, color = accent) }
        }
    }
}
