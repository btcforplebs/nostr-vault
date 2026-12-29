package com.nostrvault.ui.screens.settings

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.ViewModel
import com.nostrvault.service.audio.ValueStreamLedger
import com.nostrvault.service.audio.ValueStreamService
import com.nostrvault.ui.screens.WalletCaption
import com.nostrvault.ui.screens.WalletSectionLabel
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import dagger.hilt.android.lifecycle.HiltViewModel
import javax.inject.Inject

@HiltViewModel
class ValueStreamSettingsViewModel @Inject constructor(val stream: ValueStreamService) : ViewModel()

/**
 * "Stream sats while listening" (F4 design §4c-§4d, calls 2 and 7). Off by default. Pays from the linked NWC
 * wallet, in batches, never more than the caps. The day cap counts this device only.
 * Apple twin `Views/Settings/ValueStreamSettingsSection.swift`.
 */
@Composable
fun ValueStreamSettingsSection(model: ValueStreamSettingsViewModel = hiltViewModel()) {
    val stream = model.stream
    val s by stream.settings.collectAsState()
    val ledger by stream.ledger.collectAsState()
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        WalletSectionLabel("Streaming sats")
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
            Text("Stream sats while listening", color = PrimaryText, fontSize = 15.sp, modifier = Modifier.weight(1f))
            Switch(checked = s.enabled, onCheckedChange = { stream.update(s.copy(enabled = it)) })
        }
        if (s.enabled) {
            val rateStep = if (s.satsPerMinute < 20) 1 else 5
            StepRow("Rate", "${s.satsPerMinute} sats/min", s.satsPerMinute, rateStep, 1..1_000) {
                stream.update(s.copy(satsPerMinute = it))
            }
            StepRow("Most per episode", "${s.capPerEpisode} sats", s.capPerEpisode, 50, 10..100_000) {
                stream.update(s.copy(capPerEpisode = it))
            }
            StepRow("Most per day", "${s.capPerDay} sats", s.capPerDay, 250, 50..1_000_000) {
                stream.update(s.copy(capPerDay = it))
            }
            val today = ledger.paidPerDay[ValueStreamLedger.day(ValueStreamService.now())] ?: 0
            Row(Modifier.fillMaxWidth()) {
                Text("Paid today", color = PrimaryText, fontSize = 14.sp, modifier = Modifier.weight(1f))
                Text("$today sats", color = SecondaryText, fontSize = 14.sp)
            }
        }
        WalletCaption(
            "Pays the podcaster or artist per minute you listen, from your NWC wallet, in batches of 50 sats or " +
                "more. Your wallet's routing fee isn't counted. Each account has its own switch. The rate and " +
                "limits are for this device, all accounts together. Recipients that only take keysend are skipped.",
        )
    }
}

@Composable
private fun StepRow(title: String, value: String, current: Int, step: Int, range: IntRange, onChange: (Int) -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
        Text(title, color = PrimaryText, fontSize = 14.sp, modifier = Modifier.weight(1f))
        TextButton(onClick = { onChange((current - step).coerceIn(range)) }, enabled = current > range.first) { Text("−") }
        Text(value, color = SecondaryText, fontSize = 14.sp)
        TextButton(onClick = { onChange((current + step).coerceIn(range)) }, enabled = current < range.last) { Text("+") }
    }
}
