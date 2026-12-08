package com.nostrvault.ui.screens.live

import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.LiveStream
import com.nostrvault.data.model.TrustGate
import com.nostrvault.ui.components.LocalReactionActions
import com.nostrvault.ui.components.ReactionBurstState
import com.nostrvault.ui.components.ReactionOverlay
import com.nostrvault.ui.components.ReactionQuickBar
import com.nostrvault.ui.components.rememberReactionBurst

/**
 * Emoji reactions on a livestream (voice room plan §5b/§5c): kind 7 on the
 * stream's address, read on a REQ of its own. Blocked and muted people are
 * dropped; someone outside your web is counted with no face, the chat's
 * rule. The bubbles rise up the video's right edge, never in the chat. Web
 * twin: LiveChat.jsx 😊 button + ReactionOverlay.
 */
@Composable
internal fun rememberLiveReactions(stream: LiveStream, viewModel: LiveStreamViewModel): ReactionBurstState {
    val blocked by viewModel.blocked.collectAsState()
    return rememberReactionBurst(viewModel.reactions, stream.address) { it !in blocked }
}

/** The bubbles over the video, at its right edge. */
@Composable
internal fun LiveReactionOverlay(stream: LiveStream, reactions: ReactionBurstState, viewModel: LiveStreamViewModel, modifier: Modifier = Modifier) {
    val trusted by viewModel.trusted.collectAsState()
    val blocked by viewModel.blocked.collectAsState()
    val profiles by viewModel.profiles.collectAsState()
    val always = setOfNotNull(stream.hostPubkey, viewModel.myPubkey.ifEmpty { null })
    ReactionOverlay(reactions, profiles, showsFace = { pk -> pk !in blocked && TrustGate.allows(pk, trusted, always) }, modifier = modifier)
}

/** The composer's 😊: shows or hides the quick bar. */
@Composable
internal fun LiveReactionButton(open: Boolean, onToggle: () -> Unit) {
    IconButton(onClick = onToggle, modifier = Modifier.semantics { contentDescription = if (open) "Hide reactions" else "React" }) {
        Text("😊", fontSize = 22.sp)
    }
}

/** The quick bar above the composer: a tap sends a kind 7 and shows it at once. */
@Composable
internal fun LiveReactionBar(stream: LiveStream, reactions: ReactionBurstState, viewModel: LiveStreamViewModel) {
    ReactionQuickBar(
        preferred = LocalReactionActions.current?.defaultReaction?.invoke(),
        onPick = { e ->
            if (reactions.mayTap()) viewModel.react(stream, e) { id -> reactions.mine(id, viewModel.myPubkey, e) }
        },
        modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp),
    )
}
