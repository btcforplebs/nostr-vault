package com.nostrvault.ui.screens.live

import android.view.View
import androidx.annotation.OptIn
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.media3.common.ForwardingPlayer
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.ui.PlayerView

/**
 * A live stream's player controls (Logen 2026-12-05): no speed, no jumps and
 * no seeking. A stream plays at the broadcast's edge, and play rejoins the
 * edge (LiveRejoin). iOS: VideoPlayerControls.showsSpeedAndSkip(isLive:).
 *
 * The stock media3 controller shows speed (in its settings), rewind,
 * fast-forward and a seekable time bar only while the player offers those
 * commands, so the stream's PlayerView gets a player that does not offer them.
 */
object LivePlayerCommands {
    /** What a live stream's controller may not do. Play, pause and rejoining the edge stay. */
    val withheld: List<Int> = listOf(
        Player.COMMAND_SET_SPEED_AND_PITCH,
        Player.COMMAND_SEEK_BACK,
        Player.COMMAND_SEEK_FORWARD,
        Player.COMMAND_SEEK_IN_CURRENT_MEDIA_ITEM,
        Player.COMMAND_SEEK_TO_PREVIOUS,
        Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM,
        Player.COMMAND_SEEK_TO_NEXT,
        Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM,
    )

    /** [commands] without the withheld ones. */
    fun filter(commands: Player.Commands): Player.Commands =
        commands.buildUpon().removeAll(*withheld.toIntArray()).build()

    fun allows(command: Int): Boolean = command !in withheld
}

/** [player] as the live controller sees it: [LivePlayerCommands.withheld] are never on offer. */
@OptIn(UnstableApi::class)
internal class LiveOnlyPlayer(player: Player) : ForwardingPlayer(player) {
    override fun getAvailableCommands(): Player.Commands = LivePlayerCommands.filter(super.getAvailableCommands())

    override fun isCommandAvailable(command: Int): Boolean =
        LivePlayerCommands.allows(command) && super.isCommandAvailable(command)
}

/** Shows [player] with the stock controller, minus speed, jumps and the time bar. */
@OptIn(UnstableApi::class)
internal fun PlayerView.showLive(player: Player) {
    this.player = LiveOnlyPlayer(player)
    useController = true
    setShowRewindButton(false)
    setShowFastForwardButton(false)
    setShowPreviousButton(false)
    setShowNextButton(false)
    // A disabled bar still reads as a scrubber; the LIVE badge says where you are.
    findViewById<View>(androidx.media3.ui.R.id.exo_progress)?.visibility = View.GONE
}

/** The badge over a live stream's picture, where the scrubber would be on a clip. */
@Composable
internal fun LivePlayerBadge(modifier: Modifier = Modifier) {
    Text(
        "LIVE",
        color = Color.White,
        fontSize = 12.sp,
        fontWeight = FontWeight.Black,
        letterSpacing = 0.5.sp,
        modifier = modifier
            .background(Color(0xFFE5243B), RoundedCornerShape(4.dp))
            .padding(horizontal = 7.dp, vertical = 2.dp)
            .semantics { contentDescription = "Live" },
    )
}
