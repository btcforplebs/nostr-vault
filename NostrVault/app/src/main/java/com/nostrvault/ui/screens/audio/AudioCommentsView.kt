package com.nostrvault.ui.screens.audio

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material.icons.filled.Cancel
import androidx.compose.material.icons.filled.Favorite
import androidx.compose.material.icons.filled.FavoriteBorder
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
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
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.audio.AudioComment
import com.nostrvault.data.audio.AudioCommentTarget
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import kotlinx.coroutines.launch

/**
 * Comments and likes on a song or a podcast show or episode (Audio plan B7): a Like button with its count, a box to
 * comment, then the comments newest first with their replies under them. Only people who pass the WoT gate are
 * shown. In the player's Comments sheet, and for Ted's episode and show pages. iOS: Views/Audio/AudioCommentsView.swift.
 */
@Composable
fun AudioCommentsView(target: AudioCommentTarget, modifier: Modifier = Modifier) {
    val model: AudioCommentsViewModel = androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel(key = "comments:" + target.value)
    val loader = remember(target) { model.loader(target) }
    val tally by loader.tally.collectAsState()
    val loading by loader.isLoading.collectAsState()
    val posting by loader.isPosting.collectAsState()
    val likedLocally by loader.likedLocally.collectAsState()
    val error by loader.postError.collectAsState()
    val profiles by model.profiles.collectAsState()
    var draft by remember { mutableStateOf("") }
    var replyingTo by remember { mutableStateOf<AudioComment?>(null) }
    val scope = rememberCoroutineScope()
    val liked = loader.liked(tally, likedLocally)
    val likes = loader.likeCount(tally, likedLocally)
    val accent = LocalNostrVaultColors.current.primary

    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                if (tally.commentCount == 0) "Comments" else "Comments · ${tally.commentCount}",
                color = PrimaryText, fontSize = 17.sp, fontWeight = FontWeight.Bold,
                modifier = Modifier.weight(1f).semantics { heading() },
            )
            OutlinedButton(
                onClick = loader::like, enabled = !liked,
                modifier = Modifier.semantics { contentDescription = if (liked) "Liked, $likes" else "Like, $likes" },
            ) {
                Icon(if (liked) Icons.Filled.Favorite else Icons.Filled.FavoriteBorder, null,
                    tint = if (liked) Color.Red else PrimaryText, modifier = Modifier.size(18.dp))
                Spacer(Modifier.width(6.dp))
                Text(if (likes == 0) "Like" else "$likes", color = PrimaryText)
            }
        }
        replyingTo?.let { parent ->
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Replying to ${name(parent.pubkey, profiles)}", color = SecondaryText, fontSize = 12.sp)
                IconButton(onClick = { replyingTo = null }, modifier = Modifier.size(32.dp)) {
                    Icon(Icons.Filled.Cancel, contentDescription = "Cancel reply", tint = SecondaryText, modifier = Modifier.size(16.dp))
                }
            }
        }
        Row(verticalAlignment = Alignment.Bottom) {
            OutlinedTextField(
                value = draft, onValueChange = { draft = it }, maxLines = 5,
                placeholder = { Text(if (replyingTo == null) "Add a comment" else "Write a reply") },
                modifier = Modifier.weight(1f),
            )
            IconButton(
                onClick = {
                    val text = draft
                    val parent = replyingTo
                    scope.launch { if (loader.comment(text, parent)) { draft = ""; replyingTo = null } }
                },
                enabled = draft.isNotBlank() && !posting,
            ) {
                if (posting) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                else Icon(Icons.AutoMirrored.Filled.Send, contentDescription = "Send", tint = accent)
            }
        }
        error?.let { Text(it, color = Color.Red, fontSize = 12.sp) }
        if (tally.comments.isEmpty()) {
            if (loading) CircularProgressIndicator(Modifier.align(Alignment.CenterHorizontally).size(24.dp), strokeWidth = 2.dp)
            else Text("No comments from your web yet.", color = SecondaryText, fontSize = 13.sp)
        } else {
            tally.comments.forEach { c ->
                CommentRow(c, false, profiles, model.myPubkey, target) { replyingTo = c }
                tally.replies[c.id].orEmpty().forEach { r -> CommentRow(r, true, profiles, model.myPubkey, target) {} }
            }
        }
    }
}

@Composable
private fun CommentRow(
    c: AudioComment,
    isReply: Boolean,
    profiles: Map<String, FeedProfile>,
    me: String,
    target: AudioCommentTarget,
    onReply: () -> Unit,
) {
    Row(Modifier.fillMaxWidth().padding(start = if (isReply) 42.dp else 0.dp)) {
        com.nostrvault.ui.components.AvatarImage(profiles[c.pubkey]?.pictureURL, c.pubkey, if (isReply) 26.dp else 32.dp)
        Spacer(Modifier.width(10.dp))
        Column(Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(name(c.pubkey, profiles), color = PrimaryText, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
                Spacer(Modifier.width(6.dp))
                Text(com.nostrvault.util.RelativeTime.abbreviated(c.createdAt, System.currentTimeMillis() / 1000), color = SecondaryText, fontSize = 12.sp)
            }
            Text(c.content, color = PrimaryText, fontSize = 14.sp)
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                if (!isReply) TextButton(onClick = onReply, contentPadding = androidx.compose.foundation.layout.PaddingValues(0.dp)) {
                    Text("Reply", color = LocalNostrVaultColors.current.primary, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                }
                // Pays the commenter and names the comment and its song or episode (B8).
                if (c.pubkey != me && com.nostrvault.ui.screens.music.takesZaps(profiles[c.pubkey])) {
                    val zapModel: com.nostrvault.ui.screens.music.MusicZapViewModel = androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel()
                    AudioZapPill(c.pubkey, name(c.pubkey, profiles), zapModel,
                        item = com.nostrvault.data.audio.AudioZapItem(target, c.id), compact = true)
                }
            }
        }
    }
}

private fun name(pubkey: String, profiles: Map<String, FeedProfile>): String =
    profiles[pubkey]?.let { it.displayName?.takeIf(String::isNotBlank) ?: it.name?.takeIf(String::isNotBlank) }
        ?: (pubkey.take(8) + "…")
