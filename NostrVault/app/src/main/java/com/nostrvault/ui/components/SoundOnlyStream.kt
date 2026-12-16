package com.nostrvault.ui.components

import androidx.media3.common.C
import androidx.media3.common.Player

/**
 * A live stream heard and not seen: no picture is decoded, and the player
 * takes the stream's smallest variant. With only the video track off, an HLS
 * stream still downloaded its full-size variant (1.5–3 Mbps) for a sound
 * nobody could see. iOS `SoundOnlyStream`.
 *
 * Seen again with [lowData] on, the picture comes back capped at
 * [LOW_DATA_MAX_WIDTH]×[LOW_DATA_MAX_HEIGHT] rather than the stream's top
 * variant (media engine E1: Low data decides what loads).
 */
fun Player.setSoundOnly(soundOnly: Boolean, lowData: Boolean = false) {
    val b = trackSelectionParameters.buildUpon()
        .setTrackTypeDisabled(C.TRACK_TYPE_VIDEO, soundOnly)
        .setForceLowestBitrate(soundOnly)
    if (!soundOnly && lowData) b.setMaxVideoSize(LOW_DATA_MAX_WIDTH, LOW_DATA_MAX_HEIGHT) else b.clearVideoSizeConstraints()
    trackSelectionParameters = b.build()
}

/** The largest picture a live stream takes while Low data is on. iOS: the same 640×360 ceiling. */
const val LOW_DATA_MAX_WIDTH = 640
const val LOW_DATA_MAX_HEIGHT = 360
