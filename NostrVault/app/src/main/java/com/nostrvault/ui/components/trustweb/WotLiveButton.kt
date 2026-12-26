package com.nostrvault.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.SettingsInputAntenna
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.WotLiveSession
import com.nostrvault.service.music.MusicPlayer
import com.nostrvault.ui.navigation.FloatingButtonRow
import com.nostrvault.ui.navigation.VoiceBarInset

/**
 * The WOT tab's live button, always at the bottom left (Logen, 2026-12-23): a
 * red dot and how many are streaming, a purple dot and how many HiveTalk rooms
 * are on. Its list opens the stream or room. Nobody live: it stays, quiet, and
 * a tap says so ([onNobody]). Data: [com.nostrvault.service.WotLiveLensService],
 * the same people the rings are round. iOS `WotLiveButton`.
 */
@Composable
internal fun WotLiveButton(onNobody: (String) -> Unit, modifier: Modifier = Modifier) {
    val lens = rememberWotLiveLens()
    val sessions by lens.sessions.collectAsState()
    val hasLooked by lens.hasLooked.collectAsState()
    val context = LocalContext.current
    var listOpen by remember { mutableStateOf(false) }

    WotLiveCapsule(
        streams = sessions.count { it.kind == WotLiveSession.Kind.STREAM },
        rooms = sessions.count { it.kind == WotLiveSession.Kind.ROOM },
        emptyLine = wotNobodyLiveLine(hasLooked),
        onClick = { if (sessions.isEmpty()) onNobody(wotNobodyLiveLine(hasLooked)) else listOpen = true },
        modifier = modifier,
    )
    if (listOpen) WotLiveList(
        sessions = sessions,
        emptyLine = wotNobodyLiveLine(hasLooked),
        onPick = { session ->
            listOpen = false
            openWotLive(context, session)
        },
        onDismiss = { listOpen = false },
    )
}

/** What the button and its list say with nobody live. */
internal fun wotNobodyLiveLine(hasLooked: Boolean) = if (hasLooked) "Nobody's live right now" else "Checking who's live…"

/**
 * The live button's place: the row My Web is on, at the other end, stopping
 * short of it. The mini player and a voice room's bar use this end of the row:
 * while one is up the button sits just above it, and above the return pill.
 */
@Composable
internal fun Modifier.wotLiveSlot(): Modifier {
    val track by MusicPlayer.current.collectAsState()
    val stack = VoiceBarInset.stackAboveRow(music = track != null, voice = VoiceBarInset.showing)
    val above = if (stack > 0.dp) stack + VoiceBarInset.stackGap else 0.dp
    return this
        .padding(start = 20.dp, end = FloatingButtonRow.reservedWidth.coerceAtLeast(20.dp), bottom = FloatingButtonRow.rowBottom)
        .offset { IntOffset(0, -maxOf(above, FloatingButtonRow.lift?.value ?: 0.dp).roundToPx()) }
}

@Composable
internal fun WotLiveCapsule(streams: Int, rooms: Int, emptyLine: String, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val nobody = streams + rooms == 0
    val spoken = listOfNotNull(
        if (streams > 0) "$streams ${if (streams == 1) "stream" else "streams"}" else null,
        if (rooms > 0) "$rooms ${if (rooms == 1) "room" else "rooms"}" else null,
    ).joinToString(", ").ifEmpty { emptyLine }
    FirstThatFits(
        modifier
            .glassPillBackground()
            .clickable(onClick = onClick)
            .clearAndSetSemantics {
                role = Role.Button
                contentDescription = "Live now"
                stateDescription = spoken
                onClick(if (nobody) null else "Open the list of who's live") { onClick(); true }
            },
    ) {
        // Short of room (a small phone, large text, 100+ live) the word goes
        // first, then the larger text, then the space round it. A number never
        // wraps or is cut.
        if (!nobody) LiveLabel(streams, rooms, word = true)
        LiveLabel(streams, rooms, word = nobody)
        LiveLabel(streams, rooms, word = nobody, scaled = false)
        LiveLabel(streams, rooms, word = nobody, scaled = false, tight = true)
    }
}

@Composable
private fun LiveLabel(streams: Int, rooms: Int, word: Boolean, scaled: Boolean = true, tight: Boolean = false) {
    val points = if (tight) 12 else 14
    val style = TextStyle(
        color = if (streams + rooms == 0) Color.White.copy(alpha = 0.55f) else Color.White,
        fontSize = if (scaled) points.sp else with(LocalDensity.current) { points.dp.toSp() },
        fontWeight = FontWeight.SemiBold,
        fontFeatureSettings = "tnum",
    )
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(if (tight) 7.dp else 10.dp),
        modifier = Modifier.height(FloatingButtonRow.buttonHeight).padding(horizontal = if (tight) 9.dp else 14.dp),
    ) {
        if (streams > 0) LiveCount(streams, WotLiveSession.Kind.STREAM, style, tight)
        if (rooms > 0) LiveCount(rooms, WotLiveSession.Kind.ROOM, style, tight)
        if (streams + rooms == 0) Icon(Icons.Filled.SettingsInputAntenna, null, tint = style.color, modifier = Modifier.size(16.dp))
        if (word) OneLine("Live", style)
    }
}

@Composable
private fun LiveCount(n: Int, kind: WotLiveSession.Kind, style: TextStyle, tight: Boolean) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(if (tight) 4.dp else 5.dp)) {
        Spacer(Modifier.size(if (tight) 7.dp else 9.dp).background(WotLiveLens.color(kind), CircleShape))
        OneLine("%,d".format(n), style)
    }
}

@Composable
private fun OneLine(text: String, style: TextStyle) = Text(text, style = style, maxLines = 1, softWrap = false, overflow = TextOverflow.Visible)

/** Draws the first of [content] that fits the width at its own size, or the last. iOS `ViewThatFits`. */
@Composable
private fun FirstThatFits(modifier: Modifier, content: @Composable () -> Unit) {
    Layout(content, modifier) { measurables, constraints ->
        val sizes = measurables.map { it.measure(Constraints()) }
        val shown = sizes.firstOrNull { it.width <= constraints.maxWidth } ?: sizes.last()
        layout(shown.width, shown.height) { shown.place(0, 0) }
    }
}
