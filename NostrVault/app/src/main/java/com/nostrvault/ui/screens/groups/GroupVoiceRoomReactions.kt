package com.nostrvault.ui.screens.groups

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.ReactionBurst
import com.nostrvault.data.model.ReactionWire
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.service.CustomEmoji
import com.nostrvault.service.groups.GroupVoiceService
import com.nostrvault.ui.components.CustomEmojiImage
import com.nostrvault.ui.components.EmojiPickerSheet
import com.nostrvault.ui.components.LocalReactionActions
import com.nostrvault.ui.theme.Motion
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.ui.theme.SecondaryText
import kotlinx.coroutines.delay

/**
 * Emoji reactions inside a voice room (NIP-29 AV reactions, Logen go
 * e11876a8): a LiveKit data message to the people in the room now, nothing
 * stored ([ReactionWire]). Each one shows on its sender's face, where the
 * mute icon sits, and fades ([ReactionBurst.addFace]); no floating bubbles
 * (livestreams keep theirs). Blocked people are dropped.
 */
class RoomFacesState internal constructor() {
    private val faces = ReactionBurst.Faces()
    var shown by mutableStateOf<Map<String, ReactionBurst.Face>>(emptyMap())
        private set
    internal var version by mutableLongStateOf(0L)
        private set

    internal fun take(r: ReactionBurst.Arrival, now: Long = System.currentTimeMillis()) {
        if (ReactionBurst.addFace(faces, r, now)) refresh(now)
    }

    internal fun refresh(now: Long = System.currentTimeMillis()) {
        shown = ReactionBurst.liveFaces(faces, now)
        version++
    }

    internal fun nextFade(now: Long = System.currentTimeMillis()): Long? = ReactionBurst.nextFaceFade(faces, now)

    /** The reaction on [pubkey]'s face now, or null. */
    fun on(pubkey: String?): ReactionBurst.Face? = pubkey?.let { shown[it.lowercase()] }
}

@Composable
internal fun rememberRoomFaces(ref: GroupRef, viewModel: GroupVoiceViewModel, webFold: GroupWebFoldViewModel): RoomFacesState {
    val blocked by webFold.blocked.collectAsState()
    val accepts by rememberUpdatedState<(String) -> Boolean> { it.lowercase() !in blocked }
    val state = remember(ref) { RoomFacesState() }
    LaunchedEffect(state) { viewModel.voice.reactions.collect { if (it.mine || accepts(it.from)) state.take(it) } }
    LaunchedEffect(state, state.version) {
        val wait = state.nextFade() ?: return@LaunchedEffect
        delay(wait + 1)
        state.refresh()
    }
    return state
}

/** The reaction on a face: pops in, holds, fades out; a new send restarts it. */
@Composable
internal fun FaceReactionBadge(face: ReactionBurst.Face, size: Dp = 28.dp) {
    key(face.key) {
        val scale = remember { Animatable(if (Motion.isReduced) 1f else 0.3f) }
        val alpha = remember { Animatable(1f) }
        LaunchedEffect(Unit) {
            if (!Motion.isReduced) scale.animateTo(1f, spring(dampingRatio = Spring.DampingRatioMediumBouncy, stiffness = Spring.StiffnessMedium))
        }
        LaunchedEffect(Unit) {
            delay((face.at + ReactionBurst.FACE_MS - 400 - System.currentTimeMillis()).coerceAtLeast(0L))
            alpha.animateTo(0f, tween(400))
        }
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(size)
                .graphicsLayer { scaleX = scale.value; scaleY = scale.value; this.alpha = alpha.value }
                .background(SecondaryGroupedBg, CircleShape)
                .semantics { contentDescription = "Reacted ${face.emoji}" },
        ) { ReactionGlyph(face.emoji, face.image, size - 6.dp) }
    }
}

/** One reaction drawn: a custom emoji's image, else the emoji as text. */
@Composable
private fun ReactionGlyph(emoji: String, image: String?, size: Dp) {
    if (image != null) {
        CustomEmojiImage(CustomEmoji(emoji.removeSurrounding(":"), image), size)
    } else {
        Text(emoji, fontSize = (size.value * 0.8f).sp)
    }
}

/**
 * The emoji bar: your default reaction first, then the quick five, then
 * "more" for the full picker (with your custom emoji). Used under the room
 * grid and over the mini voice bar when it's held.
 */
@Composable
internal fun VoiceReactionBar(onPick: (String) -> Unit, onMore: () -> Unit, modifier: Modifier = Modifier) {
    val preferred = LocalReactionActions.current?.defaultReaction?.invoke()
    Row(
        horizontalArrangement = Arrangement.SpaceEvenly,
        verticalAlignment = Alignment.CenterVertically,
        modifier = modifier.semantics { contentDescription = "React" },
    ) {
        for (e in ReactionBurst.quickBar(preferred)) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier.size(44.dp).clip(CircleShape).background(SecondaryGroupedBg)
                    .clickable(onClickLabel = "React $e") { onPick(e) },
            ) { Text(e, fontSize = 24.sp) }
        }
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier.size(44.dp).clip(CircleShape).background(SecondaryGroupedBg)
                .clickable(onClickLabel = "More reactions") { onMore() },
        ) { Icon(NostrVaultIcons.Create, contentDescription = "More reactions", tint = SecondaryText) }
    }
}

/** The full picker, custom emoji included; a pick sends and closes it. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun VoiceReactionPicker(onDismiss: () -> Unit, onPick: (String) -> Unit, onPickCustom: (CustomEmoji) -> Unit) {
    EmojiPickerSheet(
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        onDismiss = onDismiss,
        onSelectEmoji = { onDismiss(); onPick(it) },
        onSelectCustom = { onDismiss(); onPickCustom(it) },
    )
}

/** Sends one reaction from the bar or picker. */
internal fun sendVoiceReaction(viewModel: GroupVoiceViewModel, emoji: String, custom: CustomEmoji? = null) {
    if (custom != null) {
        val c = ReactionWire.custom(custom.shortcode, custom.url, custom.setAddress) ?: return
        viewModel.voice.react(custom.content, c)
    } else {
        viewModel.voice.react(emoji)
    }
}

/** The bar under the grid; only shown when you may talk (a listen-only pass can't send data either). */
@Composable
internal fun RoomReactionBar(inRoom: GroupVoiceService.State.InRoom, viewModel: GroupVoiceViewModel) {
    if (!inRoom.canPublish) return
    var picker by remember { mutableStateOf(false) }
    VoiceReactionBar(
        onPick = { sendVoiceReaction(viewModel, it) },
        onMore = { picker = true },
        modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp),
    )
    if (picker) {
        VoiceReactionPicker(
            onDismiss = { picker = false },
            onPick = { sendVoiceReaction(viewModel, it) },
            onPickCustom = { sendVoiceReaction(viewModel, it.content, it) },
        )
    }
}
