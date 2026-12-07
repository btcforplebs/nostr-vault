package com.nostrvault.ui.screens.audio

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.CallSplit
import androidx.compose.material.icons.filled.Bolt
import androidx.compose.material3.AssistChip
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.audio.AudioZapItem
import com.nostrvault.data.audio.ZapSplit
import com.nostrvault.data.audio.ZapSplits
import com.nostrvault.ui.screens.feed.zapRecipientName
import com.nostrvault.ui.screens.music.MusicZapViewModel
import com.nostrvault.ui.screens.music.takesZaps
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText

/**
 * Zap a song that names its payees (NIP-57 `zap` tags, Music tab check fix 10): the pill opens who gets what (sats and
 * share each) and a Zap button that pays every one their part, each zap naming the song. A payee with no lightning
 * address is listed and left out, their share spread over the rest. Used on song rows ([compact]) and in Now Playing.
 * iOS: SongZapSplitPill.
 */
@Composable
fun SongZapSplitPill(splits: List<ZapSplit>, artist: String, zapModel: MusicZapViewModel, item: AudioZapItem?, compact: Boolean) {
    val profiles by zapModel.profiles.collectAsState()
    LaunchedEffect(splits) { zapModel.loadSplitProfiles(splits) }
    val payable = splits.filter { takesZaps(profiles[it.pubkey]) }
    val looking = splits.filter { profiles[it.pubkey] == null }
    if (payable.isEmpty()) {
        if (looking.isEmpty()) Text(cantTakeZapsNote(artist), color = SecondaryText, fontSize = 12.sp, modifier = Modifier.padding(4.dp))
        return
    }
    val total = zapModel.defaultZapSats
    val shares = ZapSplits.shares(payable, total)
    var open by remember { mutableStateOf(false) }
    Box {
        AssistChip(
            onClick = { open = true },
            label = { Text(if (compact) "$total" else "Zap $total") },
            leadingIcon = { Icon(Icons.Filled.Bolt, null, tint = Color(0xFFFF9800)) },
            trailingIcon = { Icon(Icons.AutoMirrored.Filled.CallSplit, null, Modifier.size(16.dp)) },
            modifier = Modifier.semantics { contentDescription = "Zap $artist $total sats, split ${splits.size} ways" },
        )
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            Text("Split between ${splits.size}", color = PrimaryText, fontWeight = FontWeight.SemiBold, fontSize = 14.sp,
                modifier = Modifier.padding(horizontal = 14.dp, vertical = 6.dp))
            shares.forEach { s ->
                Text("${zapRecipientName(profiles, s.pubkey)}: ${s.sats} sats (${ZapSplits.percentLabel(s.percent)})",
                    color = PrimaryText, fontSize = 13.sp, modifier = Modifier.padding(horizontal = 14.dp, vertical = 4.dp))
            }
            splits.filter { it !in payable }.forEach { s ->
                val why = if (profiles[s.pubkey] == null) "looking up…" else "can't take zaps, left out"
                Text("${zapRecipientName(profiles, s.pubkey)}: $why", color = SecondaryText, fontSize = 13.sp,
                    modifier = Modifier.padding(horizontal = 14.dp, vertical = 4.dp))
            }
            if (shares.any { it.sats == 0 }) Text("A part under 1 sat is skipped.", color = SecondaryText, fontSize = 12.sp,
                modifier = Modifier.padding(horizontal = 14.dp, vertical = 4.dp))
            HorizontalDivider()
            DropdownMenuItem(
                text = { Text("Zap $total sats") },
                leadingIcon = { Icon(Icons.Filled.Bolt, null, tint = Color(0xFFFF9800)) },
                onClick = { open = false; zapModel.zapSplit(shares, item) },
            )
        }
    }
}
