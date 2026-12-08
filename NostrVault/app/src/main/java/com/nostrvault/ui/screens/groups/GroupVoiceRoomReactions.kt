package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupVoiceSpeakerPick
import com.nostrvault.service.groups.GroupVoiceService
import com.nostrvault.ui.components.LocalReactionActions
import com.nostrvault.ui.components.ReactionBurstState
import com.nostrvault.ui.components.ReactionOverlay
import com.nostrvault.ui.components.ReactionQuickBar
import com.nostrvault.ui.components.rememberReactionBurst

/**
 * Emoji reactions inside a voice room (voice room plan §5): a LiveKit data
 * message to the people in the room now, nothing stored. Blocked people are
 * dropped; someone outside your web is counted with no face. Web twin:
 * GroupVoiceRoom.jsx's reaction bar + ReactionOverlay.
 */
@Composable
internal fun rememberRoomReactions(ref: GroupRef, viewModel: GroupVoiceViewModel, webFold: GroupWebFoldViewModel): ReactionBurstState {
    val blocked by webFold.blocked.collectAsState()
    return rememberReactionBurst(viewModel.voice.reactions, ref) { it.lowercase() !in blocked }
}

/** The bubbles over the room grid, at its right edge. */
@Composable
internal fun RoomReactionOverlay(
    reactions: ReactionBurstState,
    profiles: Map<String, FeedProfile>,
    webFold: GroupWebFoldViewModel,
    modifier: Modifier = Modifier,
) {
    val trusted by webFold.trusted.collectAsState()
    val blocked by webFold.blocked.collectAsState()
    val own by webFold.own.collectAsState()
    ReactionOverlay(reactions, profiles, showsFace = { pk -> GroupVoiceSpeakerPick.showsFace(pk, trusted, blocked, own) }, modifier = modifier)
}

/** The quick bar under the grid; only shown when you may talk (a listen-only pass can't send data either). */
@Composable
internal fun RoomReactionBar(inRoom: GroupVoiceService.State.InRoom, reactions: ReactionBurstState, viewModel: GroupVoiceViewModel) {
    if (!inRoom.canPublish) return
    val me = inRoom.people.firstOrNull { it.isMe }?.pubkey.orEmpty()
    ReactionQuickBar(
        preferred = LocalReactionActions.current?.defaultReaction?.invoke(),
        onPick = { e ->
            if (reactions.mayTap() && viewModel.voice.react(e)) reactions.mine(java.util.UUID.randomUUID().toString(), me, e)
        },
        modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp),
    )
}
