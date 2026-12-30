package com.nostrvault.ui.screens.live

import androidx.media3.exoplayer.ExoPlayer
import com.nostrvault.data.model.LiveStream
import com.nostrvault.service.music.MusicPlayer
import com.nostrvault.service.music.PlayerTrack
import com.nostrvault.ui.navigation.DeepLinkTarget
import com.nostrvault.ui.navigation.PendingDeepLink
import com.nostrvault.ui.navigation.Screen

/**
 * Leaving the player for somewhere else in the app, with the stream's sound
 * carried on in the mini player. The player sits over the nav graph rather
 * than on a route (LiveStreamHost), so it asks the nav host to open the
 * destination through [PendingDeepLink], the way a widget or a notification does.
 */
internal object LiveStreamLeave {

    /**
     * The stream keeps playing as sound in the mini player and the notification.
     * [alreadyMini] is true when the mini player was playing this stream when the
     * screen opened: it simply carries on. Otherwise the screen's own [player] goes
     * to the mini player as it is, so the sound never stops; the screen must then
     * leave it playing ([MusicPlayer.holds]). Without one, the mini player opens the stream itself.
     */
    fun minimize(
        stream: LiveStream,
        hostName: String?,
        artworkUrl: String?,
        alreadyMini: Boolean,
        player: ExoPlayer? = null,
    ) {
        if (alreadyMini) return
        val url = stream.streamingUrl ?: return
        val track = PlayerTrack(
            id = "live:${stream.address}",
            title = stream.title ?: "Live stream",
            artist = hostName ?: ("npub…" + stream.hostPubkey.takeLast(6)),
            artworkUrl = stream.imageUrl ?: stream.previewImageUrls.firstOrNull() ?: artworkUrl,
            audioUrl = url,
            durationSec = null,
            isLive = true,
            hostPubkey = stream.hostPubkey,
        )
        if (player != null) MusicPlayer.adoptLive(stream, track, player) else MusicPlayer.playLive(stream, track)
    }

    /** Opens [pubkey]'s profile behind the player. The caller closes the player after. */
    fun openProfile(pubkey: String) {
        // A route is built from it, so only a real key: anything else would match no route.
        if (!isPubkey(pubkey)) return
        PendingDeepLink.post(DeepLinkTarget(Screen.Profile.createRoute(pubkey)))
    }

    /** 64 lowercase hex characters: the only shape a profile route takes. */
    fun isPubkey(value: String): Boolean = value.length == 64 && value.all { it in '0'..'9' || it in 'a'..'f' }

    /**
     * Opens the composer with [text] in it. Nothing is posted until the user taps Post.
     * [groupRelay]: the only relay the note goes to, for a stream opened in Groups.
     */
    fun compose(text: String, groupRelay: String? = null) {
        PendingDeepLink.post(DeepLinkTarget(Screen.ComposeNote.createRoute(text = text, relays = groupRelay?.let(::listOf))))
    }
}
