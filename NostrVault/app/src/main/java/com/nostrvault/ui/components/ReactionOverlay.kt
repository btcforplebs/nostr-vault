package com.nostrvault.ui.components

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.ReactionBurst
import com.nostrvault.ui.theme.Motion
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.SecondaryGroupedBg
import androidx.compose.foundation.border
import androidx.compose.ui.draw.clip
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow

/**
 * What a room or stream's reaction overlay draws ([ReactionBurst]): arrivals
 * from either transport go in, a few bubbles come out. Lives on Main.
 */
@Stable
class ReactionBurstState internal constructor() {
    private val burst = ReactionBurst.Burst()
    private val gate = ReactionBurst.SendGate()
    var bubbles by mutableStateOf<List<ReactionBurst.Bubble>>(emptyList())
        private set
    /** Bumped on every change, so the fade timer re-arms. */
    internal var version by mutableLongStateOf(0L)
        private set

    internal fun take(r: ReactionBurst.Arrival, now: Long = System.currentTimeMillis()) {
        if (ReactionBurst.add(burst, r, now)) refresh(now)
    }

    internal fun refresh(now: Long = System.currentTimeMillis()) {
        bubbles = ReactionBurst.live(burst, now)
        version++
    }

    internal fun nextFade(now: Long = System.currentTimeMillis()): Long? = ReactionBurst.nextFade(burst, now)

    /** A tap may go out now (one per 300 ms). */
    fun mayTap(now: Long = System.currentTimeMillis()): Boolean = gate.allow(now)

    /** Your own reaction, shown at once; its echo (same [id]) is dropped. */
    fun mine(id: String, from: String, emoji: String) =
        take(ReactionBurst.Arrival(id, from.ifEmpty { "me" }, emoji, System.currentTimeMillis(), mine = true))
}

/**
 * A burst for [arrivals] that starts fresh when [key] (the room or stream)
 * changes. [accept] drops a sender (blocked or muted). The fade timer runs
 * only while a bubble is up.
 */
@Composable
fun rememberReactionBurst(arrivals: Flow<ReactionBurst.Arrival>, key: Any?, accept: (String) -> Boolean = { true }): ReactionBurstState {
    val state = remember(key) { ReactionBurstState() }
    val accepts by rememberUpdatedState(accept)
    LaunchedEffect(state, arrivals) { arrivals.collect { if (accepts(it.from)) state.take(it) } }
    LaunchedEffect(state, state.version) {
        val wait = state.nextFade() ?: return@LaunchedEffect
        delay(wait + 1)
        state.refresh()
    }
    return state
}

/**
 * The bubbles, rising up the right edge of the video or room grid: emoji,
 * "×N" when N > 1, up to 3 tiny faces. Never in the chat column. A face
 * shows only when [showsFace] says so (your web); anyone else is counted
 * with no picture loaded. Reduce motion: they fade in place.
 */
@Composable
fun ReactionOverlay(
    state: ReactionBurstState,
    profiles: Map<String, FeedProfile>,
    showsFace: (String) -> Boolean,
    modifier: Modifier = Modifier,
) {
    val reduced by Motion.reducedUpdates.collectAsState()
    Column(
        horizontalAlignment = Alignment.End,
        verticalArrangement = Arrangement.spacedBy(6.dp, Alignment.Bottom),
        modifier = modifier.padding(8.dp),
    ) {
        for (b in state.bubbles) key(b.key) {
            var shown by remember { mutableStateOf(false) }
            // In at once; out 0.2 s before the burst drops it, and back in if a new tap restarted its fade.
            LaunchedEffect(b.lastAt) {
                shown = true
                delay((b.lastAt + ReactionBurst.GROUP_MS - 200 - System.currentTimeMillis()).coerceAtLeast(0L))
                shown = false
            }
            AnimatedVisibility(
                visible = shown,
                enter = if (reduced) fadeIn(tween(200)) else fadeIn(tween(200)) + slideInVertically(tween(400)) { it },
                exit = if (reduced) fadeOut(tween(200)) else fadeOut(tween(200)) + slideOutVertically(tween(400)) { -it },
            ) { BubbleChip(b, profiles, showsFace) }
        }
    }
}

@Composable
private fun BubbleChip(b: ReactionBurst.Bubble, profiles: Map<String, FeedProfile>, showsFace: (String) -> Boolean) {
    val label = if (b.count > 1) "${b.emoji} ${b.count} times" else b.emoji
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .background(Color.Black.copy(alpha = 0.55f), RoundedCornerShape(16.dp))
            // Your own reaction is outlined, as on Apple and web (UX pass 2026-12-09).
            .then(if (b.mine) Modifier.border(1.5.dp, LocalNostrVaultColors.current.primary, RoundedCornerShape(16.dp)) else Modifier)
            .padding(horizontal = 8.dp, vertical = 4.dp)
            .clearAndSetSemantics { contentDescription = label },
    ) {
        Text(b.emoji, fontSize = 22.sp)
        if (b.count > 1) {
            Spacer(Modifier.width(4.dp))
            Text("×${b.count}", color = Color.White, fontSize = 13.sp)
        }
        for (pk in b.faces.take(ReactionBurst.FACES)) {
            Spacer(Modifier.width(3.dp))
            if (pk.length == 64) {
                AvatarImage(url = profiles[pk]?.pictureURL, pubkey = pk, size = 16.dp, load = showsFace(pk))
            } else {
                Box(Modifier.size(16.dp).background(Color.White.copy(alpha = 0.3f), CircleShape))
            }
        }
    }
}

/**
 * The quick bar: 6 emoji, your default reaction first. A tap sends; a long
 * press on any of them opens the full picker.
 */
@OptIn(ExperimentalFoundationApi::class, ExperimentalMaterial3Api::class)
@Composable
fun ReactionQuickBar(preferred: String?, onPick: (String) -> Unit, modifier: Modifier = Modifier) {
    var picker by remember { mutableStateOf(false) }
    Row(
        horizontalArrangement = Arrangement.SpaceEvenly,
        modifier = modifier.semantics { contentDescription = "React" },
    ) {
        for (e in ReactionBurst.quickBar(preferred)) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(44.dp)
                    .clip(CircleShape)
                    .background(SecondaryGroupedBg)
                    .combinedClickable(
                        onClickLabel = "React $e",
                        onLongClickLabel = "More reactions",
                        onClick = { onPick(e) },
                        onLongClick = { picker = true },
                    ),
            ) { Text(e, fontSize = 24.sp) }
        }
    }
    if (picker) {
        EmojiPickerSheet(
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            onDismiss = { picker = false },
            onSelectEmoji = { picker = false; onPick(it) },
        )
    }
}
