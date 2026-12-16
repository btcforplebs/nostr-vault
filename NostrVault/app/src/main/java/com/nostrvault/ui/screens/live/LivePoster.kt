package com.nostrvault.ui.screens.live

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.ContentScale
import androidx.media3.common.Player
import coil.compose.AsyncImage

/**
 * The stream's image over its picture until the first frame is drawn, then a short fade. Opened
 * cold, or reopened from the mini player (which played sound only, with no picture to show yet),
 * the box was black for the 2-6 s the player takes to fetch a video variant. Touches go through to
 * the player's controls. None in Low data: it is a banner-type picture (media rules). iOS: the
 * stream image cover until onReadyForDisplay.
 */
@Composable
internal fun LivePoster(player: Player, imageUrl: String?, lowData: Boolean, modifier: Modifier = Modifier) {
    var framed by remember(player) { mutableStateOf(false) }
    DisposableEffect(player) {
        val listener = object : Player.Listener {
            override fun onRenderedFirstFrame() { framed = true }
        }
        player.addListener(listener)
        onDispose { player.removeListener(listener) }
    }
    if (imageUrl.isNullOrBlank() || lowData) return
    AnimatedVisibility(visible = !framed, enter = androidx.compose.animation.EnterTransition.None, exit = fadeOut(tween(150)), modifier = modifier) {
        AsyncImage(model = imageUrl, contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
    }
}
