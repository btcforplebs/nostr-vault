package com.nostrvault.ui.screens.audio

import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.components.AvatarImage
import com.nostrvault.ui.screens.music.MusicActions
import com.nostrvault.ui.screens.music.MusicSectionTitle
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText

/**
 * "Listening now" (gruuv fit item 5): who you follow is playing what, from their music status. A tap opens their
 * profile. Hidden while nobody is. iOS: NostrNowPlayingRow.swift.
 */
@Composable
fun NostrNowPlayingRow(actions: MusicActions) {
    val model: NostrNowPlayingViewModel = androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel()
    val listening by model.listening.collectAsState()
    val profiles by model.profiles.collectAsState()
    val blocked by actions.blockedPubkeys.collectAsState()
    val follows = actions.followedPubkeys()
    LaunchedEffect(follows.size, blocked) { model.load(follows, blocked) }
    if (listening.isEmpty()) return
    Column(Modifier.fillMaxWidth()) {
        MusicSectionTitle("Listening now")
        Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(16.dp)) {
            for (s in listening) {
                val p = profiles[s.pubkey]
                val name = p?.displayName?.takeIf(String::isNotBlank) ?: p?.name?.takeIf(String::isNotBlank) ?: "Someone"
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.widthIn(max = 260.dp)
                        .clickable(role = Role.Button) { actions.onOpenProfile(s.pubkey) }
                        .padding(vertical = 4.dp)
                        .semantics { contentDescription = "$name is listening to ${s.text}" },
                ) {
                    AvatarImage(url = p?.pictureURL, pubkey = s.pubkey, size = 36.dp, displayName = name)
                    Spacer(Modifier.width(8.dp))
                    Column {
                        Text(name, color = PrimaryText, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(s.text, color = SecondaryText, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
        }
    }
}
