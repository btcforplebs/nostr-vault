package com.nostrvault.ui.screens.audio

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.audio.AudioCommentTarget
import com.nostrvault.data.audio.AudioZapItem
import com.nostrvault.data.audio.BoostPlan
import com.nostrvault.service.audio.BoostSender
import com.nostrvault.service.audio.ValueRecipients
import com.nostrvault.service.audio.ValueStreamLedger
import com.nostrvault.service.audio.ValueStreamService
import com.nostrvault.service.music.PlayerTrack
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import kotlinx.coroutines.launch

/**
 * Boost (F4 design §4e): pick an amount, write a message, see who gets what and the fee, then send. Each recipient is
 * zapped when its LNURL takes zaps, else paid with a `"Boost @12:34 · …"` comment ([BoostPlan], [BoostSender]). Paid
 * with the linked NWC wallet. Apple twin `Views/Audio/BoostSheet.swift`.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun BoostSheet(
    track: PlayerTrack,
    show: String,
    recipients: List<ValueStreamLedger.Recipient>,
    /** Where the listener was when they opened it, for the comment. */
    seconds: Double,
    model: StreamPillViewModel,
    onDismiss: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    val profiles by model.nostr.profiles.collectAsState()
    var sats by remember { mutableStateOf(BoostPlan.presets[1]) }
    var custom by remember { mutableStateOf("") }
    var message by remember { mutableStateOf("") }
    var sending by remember { mutableStateOf(false) }
    var asksAgain by remember { mutableStateOf(false) }
    var results by remember { mutableStateOf<Map<String, BoostSender.Result>?>(null) }
    val amount = BoostPlan.amount(custom, sats)
    val payments = BoostPlan.payments(amount, recipients)
    val locked = sending || results != null

    fun name(r: ValueStreamLedger.Recipient): String =
        r.pubkey?.let { profiles[it]?.bestName?.takeIf { n -> n.isNotBlank() } }
            ?: if (r.isFee) r.name?.let { "$it (app)" } ?: "App" else r.name ?: if (r.lacksAddress) r.address.take(8) else r.address

    ModalBottomSheet(
        // Closing never stops a boost that is being sent: it runs in [BoostSender].
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
    ) {
        Column(
            Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Boost $show", color = PrimaryText, fontSize = 20.sp, fontWeight = FontWeight.Bold, maxLines = 2, modifier = Modifier.weight(1f))
                TextButton(onClick = onDismiss) { Text(if (sending) "Close" else if (results == null) "Cancel" else "Done") }
            }
            Text("Amount", color = SecondaryText, fontSize = 13.sp)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                BoostPlan.presets.forEach { p ->
                    FilterChip(
                        selected = custom.isBlank() && sats == p, enabled = !locked && custom.isBlank(),
                        onClick = { sats = p }, label = { Text("$p") },
                    )
                }
            }
            OutlinedTextField(
                value = custom, onValueChange = { custom = it }, enabled = !locked,
                label = { Text("Other amount (sats)") }, singleLine = true, modifier = Modifier.fillMaxWidth(),
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
            )
            if (amount == 0L) Text("Type a whole number of sats, up to ${"%,d".format(BoostPlan.MAX_SATS)}.", color = SecondaryText, fontSize = 12.sp)
            OutlinedTextField(
                value = message, onValueChange = { message = it }, enabled = !locked, label = { Text("Message") },
                minLines = 1, maxLines = 4, modifier = Modifier.fillMaxWidth(),
            )
            Text(
                "Sent as \"Boost @${BoostPlan.timestamp(seconds)} · ${track.title}: …\", or as the zap's note where they take zaps.",
                color = SecondaryText, fontSize = 12.sp,
            )
            Text("Who gets it", color = SecondaryText, fontSize = 13.sp)
            payments.forEach { p ->
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(name(p.recipient), color = PrimaryText, fontSize = 15.sp)
                        Text(p.recipient.address, color = SecondaryText, fontSize = 12.sp)
                    }
                    when (val r = results?.get(p.recipient.address)) {
                        null -> Text("${p.sats} sats", color = SecondaryText, fontSize = 14.sp)
                        BoostSender.Result.Paid -> Text("✓ Paid", color = Color(0xFF34C759), fontSize = 14.sp)
                        BoostSender.Result.MayStillSettle -> Text("Waiting on the wallet", color = Color(0xFFFF9500), fontSize = 14.sp)
                        is BoostSender.Result.Failed -> Text("✕ ${r.why}", color = Color(0xFFFF3B30), fontSize = 13.sp, textAlign = TextAlign.End, modifier = Modifier.weight(1f))
                    }
                }
            }
            BoostPlan.skipped(recipients, payments).forEach { r ->
                Row {
                    Text(name(r), color = SecondaryText, fontSize = 14.sp, modifier = Modifier.weight(1f))
                    Text(ValueRecipients.skippedReason(r), color = SecondaryText, fontSize = 14.sp)
                }
            }
            Text(BoostPlan.FEE_LINE, color = SecondaryText, fontSize = 12.sp)
            if (sending) {
                Text("Your boost is being sent and can't be cancelled. If you close this, it carries on.", color = SecondaryText, fontSize = 13.sp)
            } else if (asksAgain) {
                Text(BoostSender.ASK_AGAIN, color = Color(0xFFFF9500), fontSize = 13.sp)
            }
            if (results == null) {
                Button(
                    enabled = payments.isNotEmpty() && !sending,
                    onClick = {
                        val toPay = payments
                        val context = BoostSender.Context(track.title, seconds, message, item(track), model.nostr.lockPostingAccount())
                        // One key per song or episode, so closing this and opening Boost again still asks.
                        val boost = model.sender.start("boost:${track.id}", toPay, context)
                        asksAgain = boost == null
                        if (boost != null) {
                            sending = true
                            scope.launch {
                                try {
                                    results = boost.await()
                                } finally {
                                    sending = false
                                }
                            }
                        }
                    },
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    if (sending) CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                    else Text("Send ${BoostPlan.total(payments)} sats")
                }
            }
        }
    }
}

/** The episode (NIP-73) or the Nostr song (its address) the boost's zaps name. */
private fun item(track: PlayerTrack): AudioZapItem {
    track.podcast?.let { return it.zapItem }
    val address = (track.source as? com.nostrvault.service.audio.AudioSource.NostrTrack)?.address
    val target = address?.let { AudioCommentTarget.track(it) }
    return if (ValueStreamService.songAuthor(track) != null && target != null) AudioZapItem(target) else AudioZapItem()
}
