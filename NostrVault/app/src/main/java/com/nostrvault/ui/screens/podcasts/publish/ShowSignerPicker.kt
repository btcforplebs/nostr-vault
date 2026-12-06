package com.nostrvault.ui.screens.podcasts.publish

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.selection.selectable
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.podcast.ShowPublishFlow
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText

/**
 * New show: who signs it (Logen 9f8514ac). "Publish as me" is the default and greys out once the account already is
 * a show (10154 is replaceable, one per account) or when no relay answered the check. Apple twin `ShowSignerPicker`.
 */
@Composable
fun ShowSignerPicker(signer: ShowPublishFlow.Signer, slot: ShowPublishFlow.AsMeSlot?, onPick: (ShowPublishFlow.Signer) -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text("Who publishes it", color = PrimaryText, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
        Option("Publish as me", signer == ShowPublishFlow.Signer.AS_ME, enabled = slot == ShowPublishFlow.AsMeSlot.FREE) {
            onPick(ShowPublishFlow.Signer.AS_ME)
        }
        Option("Separate show key", signer == ShowPublishFlow.Signer.OWN_KEY, enabled = true) {
            onPick(ShowPublishFlow.Signer.OWN_KEY)
        }
        when {
            slot == null -> Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 2.dp)
                Text("Checking your relays…", color = SecondaryText, fontSize = 12.sp)
            }
            else -> ShowPublishFlow.asMeBlocked(slot)?.let { Text(it, color = SecondaryText, fontSize = 12.sp) }
        }
        Text(ShowPublishFlow.signerNote(signer), color = SecondaryText, fontSize = 12.sp)
    }
}

@Composable
private fun Option(title: String, selected: Boolean, enabled: Boolean, onClick: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().alpha(if (enabled) 1f else 0.4f)
            .selectable(selected = selected, enabled = enabled, role = Role.RadioButton, onClick = onClick),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        RadioButton(selected = selected, onClick = null, enabled = enabled)
        Text(title, color = PrimaryText, fontSize = 14.sp)
    }
}
