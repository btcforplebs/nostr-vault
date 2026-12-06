package com.nostrvault.ui.screens.audio.publish

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.size
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.service.audio.AudioPublishPlan
import com.nostrvault.service.audio.AudioPublishService
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import java.net.URI

/**
 * One row per server while an episode or song uploads: ✅ / ⏳ / ❌ with the reason (F4 design §1a step 4), plus the
 * Vault note. Apple twin `AudioUploadRows.swift`.
 */
@Composable
fun AudioUploadRows(service: AudioPublishService) {
    val order by service.order.collectAsState()
    val rows by service.rows.collectAsState()
    val note by service.vaultNote.collectAsState()
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        for (server in order) {
            val status = rows[server] ?: AudioPublishPlan.Status.Waiting
            Row(
                Modifier.semantics(mergeDescendants = true) {},
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                if (status == AudioPublishPlan.Status.Sending) {
                    CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 2.dp)
                } else {
                    Text(status.symbol, fontSize = 13.sp)
                }
                Text(runCatching { URI(server).host }.getOrNull() ?: server, color = PrimaryText, fontSize = 13.sp,
                    fontWeight = FontWeight.Medium, modifier = Modifier.weight(1f))
                Text(caption(status), color = SecondaryText, fontSize = 12.sp)
            }
        }
        note?.let { Text(it, color = SecondaryText, fontSize = 12.sp) }
    }
}

fun caption(status: AudioPublishPlan.Status): String = when (status) {
    AudioPublishPlan.Status.Waiting -> "Waiting"
    AudioPublishPlan.Status.Sending -> "Sending"
    is AudioPublishPlan.Status.Done -> "Has it"
    is AudioPublishPlan.Status.Failed -> status.why
}
