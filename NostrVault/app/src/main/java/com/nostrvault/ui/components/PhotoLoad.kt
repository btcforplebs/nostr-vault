package com.nostrvault.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.request.ImageRequest
import com.nostrvault.data.model.MediaHint
import com.nostrvault.data.model.MediaPolicy
import com.nostrvault.data.model.MediaPolicy.PhotoPurpose
import com.nostrvault.data.model.MediaPolicy.PhotoSource
import com.nostrvault.service.PhotoReadCap
import com.nostrvault.service.rememberLowData
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.TertiaryGroupedBg

/**
 * What one photo loads ([MediaPolicy.photoSource]): [model] is the small copy
 * or the original, or null for a tap box showing [sizeLabel]. [readCap] goes
 * on the request ([withReadCap]); past it the load fails with
 * [PhotoReadCap.PhotoOverCap] and the tile turns into a tap box too.
 */
data class PhotoLoad(val model: String?, val readCap: Long, val sizeLabel: String?) {
    val isTap: Boolean get() = model == null
}

/** Photos someone tapped to load in Low data this session: they stay loaded when scrolled back to. */
object TappedPhotos {
    val urls = mutableStateListOf<String>()

    fun tap(url: String) {
        if (url !in urls) urls.add(url)
    }
}

/** The plan for [url] in a note with [tags], for [purpose], now. Pure, for tests and non-UI callers. */
fun photoLoad(url: String, tags: List<List<String>>, purpose: PhotoPurpose, lowData: Boolean, tapped: Boolean): PhotoLoad =
    photoLoad(url, MediaHint.of(tags, url), purpose, lowData, tapped)

/** [photoLoad] from a hint already parsed (group messages keep theirs). */
fun photoLoad(url: String, hint: MediaHint?, purpose: PhotoPurpose, lowData: Boolean, tapped: Boolean): PhotoLoad {
    val small = hint?.smallCopy
    return when (val source = MediaPolicy.photoSource(purpose, hint?.bytes, small != null, lowData, tapped)) {
        PhotoSource.SMALL -> PhotoLoad(small, 0, null)
        PhotoSource.TAP -> PhotoLoad(null, 0, MediaPolicy.sizeLabel(hint?.bytes))
        PhotoSource.ORIGINAL -> PhotoLoad(url, MediaPolicy.photoReadCap(purpose, source, lowData, tapped), null)
    }
}

/** [photoLoad] with Low data and this session's taps. */
@Composable
fun rememberPhotoLoad(url: String, tags: List<List<String>>, purpose: PhotoPurpose): PhotoLoad {
    val lowData = rememberLowData()
    val tapped = url in TappedPhotos.urls
    return remember(url, tags, purpose, lowData, tapped) { photoLoad(url, tags, purpose, lowData, tapped) }
}

/** [rememberPhotoLoad] from a parsed hint. */
@Composable
fun rememberPhotoLoad(url: String, hint: MediaHint?, purpose: PhotoPurpose): PhotoLoad {
    val lowData = rememberLowData()
    val tapped = url in TappedPhotos.urls
    return remember(url, hint, purpose, lowData, tapped) { photoLoad(url, hint, purpose, lowData, tapped) }
}

/**
 * A threaded line's or quote's thumbnail with Low data off: a video's poster
 * (or its frame), a photo's small copy when the note names one, else the photo.
 */
fun threadThumbModel(tags: List<List<String>>, url: String): String =
    if (isVideoUrl(url)) feedImageModel(tags, url) else MediaHint.of(tags, url)?.smallCopy ?: url

/** Puts Low data's read cap on an image request (0: none). */
fun ImageRequest.Builder.withReadCap(cap: Long): ImageRequest.Builder =
    if (cap > 0) setHeader(PhotoReadCap.HEADER, cap.toString()) else this

/** True when a failed load stopped at Low data's cap (show the tap box, not "failed"). */
fun Throwable?.isOverReadCap(): Boolean {
    var t = this
    while (t != null) {
        if (t is PhotoReadCap.PhotoOverCap) return true
        t = t.cause
    }
    return false
}

/** The size a capped load learned from the server, if it said. */
fun Throwable?.overCapBytes(): Long? {
    var t = this
    while (t != null) {
        if (t is PhotoReadCap.PhotoOverCap) return t.bytes
        t = t.cause
    }
    return null
}

/**
 * Low data's tap box: a photo that waits for a tap, with its size when known.
 * A tap loads the original ([TappedPhotos]).
 */
@Composable
fun TapToLoadPhoto(url: String, sizeLabel: String?, modifier: Modifier = Modifier, compact: Boolean = false) {
    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier
            .background(TertiaryGroupedBg)
            .clickable(onClickLabel = "Load photo") { TappedPhotos.tap(url) }
            .semantics { contentDescription = "Photo, ${sizeLabel ?: "large"}. Tap to load." },
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.padding(8.dp)) {
            Icon(NostrVaultIcons.Media, contentDescription = null, tint = SecondaryText, modifier = Modifier.size(if (compact) 20.dp else 28.dp))
            if (!compact || sizeLabel != null) {
                Text(
                    text = if (compact) sizeLabel.orEmpty() else listOfNotNull(sizeLabel, "Tap to load").joinToString(" · "),
                    color = SecondaryText,
                    fontSize = if (compact) 11.sp else 13.sp,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.padding(top = 4.dp),
                )
            }
        }
    }
}
