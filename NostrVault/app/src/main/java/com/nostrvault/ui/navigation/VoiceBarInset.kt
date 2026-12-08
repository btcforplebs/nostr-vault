package com.nostrvault.ui.navigation

import androidx.compose.animation.core.animateDpAsState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.nostrvault.ui.theme.Motion

/**
 * The group voice room's "in a room" bar ([com.nostrvault.ui.screens.groups.GroupVoiceInRoomBar])
 * stacked above the tab bar, for the things that must clear it: the return
 * pill sits above it and the feed's last post scrolls clear of it. The bar
 * sets [showing] while it is on screen; both move back down when it goes.
 * Apple twin: the dock's bottom inset counting the voice bar (#3288).
 */
object VoiceBarInset {
    /** The gap between the voice bar and the mini player under it (Apple dock spacing). */
    val stackGap: Dp = 6.dp

    /** True while the voice bar is drawn above the tab bar. */
    var showing: Boolean by mutableStateOf(false)
        internal set

    /** The bar's height plus the gap under it while it shows; zero otherwise. */
    fun height(showing: Boolean): Dp =
        if (showing) FloatingButtonRow.miniPlayerHeight + stackGap else 0.dp

    /**
     * How far the stacked bars (voice bar over the mini player) reach above
     * the button row's bottom edge; zero when neither shows.
     */
    fun stackAboveRow(music: Boolean, voice: Boolean): Dp = when {
        music && voice -> FloatingButtonRow.miniPlayerHeight * 2 + stackGap
        music || voice -> FloatingButtonRow.miniPlayerHeight
        else -> 0.dp
    }

    /** [height], eased, for padding that should glide rather than jump. */
    @Composable
    fun animatedHeight(): Dp {
        val lift by animateDpAsState(height(showing), Motion.bannerIn(), label = "voiceBarInset")
        return lift
    }
}
