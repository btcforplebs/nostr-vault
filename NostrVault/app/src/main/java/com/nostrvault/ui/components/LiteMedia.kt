package com.nostrvault.ui.components

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.platform.LocalContext
import com.nostrvault.vaultguide.FillYourFeedPhase
import com.nostrvault.vaultguide.FillYourVaultCoordinator
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * Light media while a new account fills its feed and on a slow link (Logen's
 * go ee12548d, first-run report 2026-12-03): thumbnails only and no
 * autoplay, so the first screen of strangers loads fast and a phone on a bad
 * signal isn't busy pulling videos while someone is trying to find people.
 *
 * - A video shows its poster (the `imeta` `image` or `thumb`) and never
 *   plays inline. With no poster, nothing is fetched: Coil would otherwise
 *   download the video to read a frame out of it.
 * - A photo loads its `imeta` `thumb` when the author gave one; otherwise
 *   the photo itself, decoded small.
 * - Tapping still opens the full media viewer, which loads everything.
 */
object LiteMedia {
    /** Decode size for a photo with no thumbnail, in px (the feed asks 800). */
    const val PHOTO_DECODE_PX = 400

    /** Below this the link counts as slow (about 3G). */
    const val SLOW_KBPS = 2_000

    private val _slowLink = MutableStateFlow(false)
    val slowLink: StateFlow<Boolean> = _slowLink.asStateFlow()

    @Volatile private var started = false

    /** Slow: a known downstream estimate under [SLOW_KBPS], or Data Saver on for this app. */
    fun isSlow(downKbps: Int, dataSaverOn: Boolean): Boolean =
        dataSaverOn || (downKbps in 1 until SLOW_KBPS)

    /**
     * On while the guide is up (a card, or browsing with the meter), while a
     * new account is still short of 5 ([FillYourVaultCoordinator.locked]),
     * and on a slow link. A meter someone kept after 5 doesn't count.
     */
    fun isOn(phase: FillYourFeedPhase, locked: Boolean, slow: Boolean): Boolean =
        slow || locked || phase != FillYourFeedPhase.OFF

    /**
     * What a feed row asks Coil for while light: a video's poster or nothing,
     * a photo's thumbnail or the photo.
     */
    fun imageModel(tags: List<List<String>>, url: String): String? =
        if (isVideoUrl(url)) {
            (imetaField(tags, url, "image") ?: imetaField(tags, url, "thumb"))?.takeIf(::isWebUrl)
        } else {
            imetaField(tags, url, "thumb")?.takeIf(::isWebUrl) ?: url
        }

    private fun isWebUrl(s: String): Boolean =
        s.startsWith("https://", ignoreCase = true) || s.startsWith("http://", ignoreCase = true)

    /** Watches the default network once per process. */
    fun ensureStarted(context: Context) {
        if (started) return
        synchronized(this) {
            if (started) return
            started = true
        }
        val cm = context.applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
        fun update(caps: NetworkCapabilities?) {
            val saver = cm.restrictBackgroundStatus == ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED
            _slowLink.value = isSlow(caps?.linkDownstreamBandwidthKbps ?: 0, saver)
        }
        runCatching {
            update(cm.getNetworkCapabilities(cm.activeNetwork))
            cm.registerDefaultNetworkCallback(object : ConnectivityManager.NetworkCallback() {
                override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) = update(caps)
            })
        }
    }
}

/** True while feed media should load light ([LiteMedia]). */
@Composable
fun rememberLiteMedia(): Boolean {
    LiteMedia.ensureStarted(LocalContext.current)
    val phase by FillYourVaultCoordinator.phase.collectAsState()
    val locked by FillYourVaultCoordinator.locked.collectAsState()
    val slow by LiteMedia.slowLink.collectAsState()
    return LiteMedia.isOn(phase, locked, slow)
}
