package com.nostrvault.ui.screens.audio.publish

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.audio.ZapSplits
import com.nostrvault.relay.HavenBridge
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText

/**
 * "Split zaps" in the song publish form (Music tab check fix 10): payees by npub with a weight each, written as NIP-57
 * `zap` tags. No rows pays you, as before. Adding the first row puts you in it, so you keep a share unless you remove
 * yourself. Shows each payee's share as you type. iOS: ZapSplitEditor.
 */
@Composable
fun ZapSplitEditor(rows: List<ZapSplits.DraftRow>, ownerHex: String, onChange: (List<ZapSplits.DraftRow>) -> Unit) {
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text("Split zaps", color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
        Text(
            if (rows.isEmpty()) "Zaps go to you. Add people to share them by weight."
            else "Each payee gets their weight's share of every zap.",
            color = SecondaryText, fontSize = 12.sp,
        )
        val (splits, problem) = ZapSplits.fromDraft(rows, HavenBridge::decodeNpub)
        val percents = if (problem == null) {
            val sum = splits.sumOf { it.weight }
            splits.associate { it.pubkey to ZapSplits.percentLabel(100 * it.weight / sum) }
        } else emptyMap()
        rows.forEachIndexed { i, row ->
            Row(verticalAlignment = Alignment.CenterVertically) {
                OutlinedTextField(
                    value = row.who, onValueChange = { v -> onChange(rows.toMutableList().also { it[i] = row.copy(who = v) }) },
                    label = { Text("npub") }, singleLine = true, modifier = Modifier.weight(1f),
                )
                Spacer8()
                OutlinedTextField(
                    value = row.weight, onValueChange = { v -> onChange(rows.toMutableList().also { it[i] = row.copy(weight = v) }) },
                    label = { Text("Weight") }, singleLine = true, modifier = Modifier.width(84.dp),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                )
                IconButton(onClick = { onChange(rows.toMutableList().also { it.removeAt(i) }) }) {
                    Icon(Icons.Filled.Close, contentDescription = "Remove payee")
                }
            }
            val hex = ZapSplits.fromDraft(listOf(row), HavenBridge::decodeNpub).first.firstOrNull()?.pubkey
            hex?.let { percents[it] }?.let { Text(it + if (hex == ownerHex) " (you)" else "", color = SecondaryText, fontSize = 12.sp) }
        }
        TextButton(onClick = {
            val me = HavenBridge.encodeNpub(ownerHex).orEmpty()
            onChange(if (rows.isEmpty()) listOf(ZapSplits.DraftRow(me), ZapSplits.DraftRow()) else rows + ZapSplits.DraftRow())
        }) { Text("Add payee") }
        if (problem != null) Text(problem, color = SecondaryText, fontSize = 12.sp)
    }
}

@Composable
private fun Spacer8() = androidx.compose.foundation.layout.Spacer(Modifier.width(8.dp))
