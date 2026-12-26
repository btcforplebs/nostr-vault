package com.nostrvault.ui.components

import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.layout
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import java.io.File
import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * The shapes of note media, so a photo, GIF or video never changes its row's
 * height on screen (Logen 12-22). A row takes the shape it knows when it is
 * made, or a 4:3 box, and keeps it ([HeldMediaBox]). What the picture turns out
 * to be is remembered for the next time ([MediaAspectCache]). iOS:
 * `MediaShapes.swift`.
 */

/**
 * Width ÷ height from a NIP-92 `imeta` tag's `dim <w>x<h>` field, or null.
 *
 * `imeta` is a flat tag: `["imeta", "url https://…", "dim 3024x4032", "m image/jpeg"]`.
 * An impossible size (`100000x1`) counts as none: it made a box with no height.
 */
internal fun imetaAspectRatio(tags: List<List<String>>, url: String): Float? {
    val dim = imetaField(tags, url, "dim") ?: return null
    val parts = dim.split('x', 'X')
    if (parts.size != 2) return null
    val w = parts[0].trim().toFloatOrNull() ?: return null
    val h = parts[1].trim().toFloatOrNull() ?: return null
    if (w <= 0f || h <= 0f) return null
    return (w / h).takeIf(::isMediaShape)
}

/**
 * The value of one field (`dim`, `blurhash`, `image`, …) in the NIP-92 `imeta`
 * tag whose `url` is [url], or null. A field from another URL's tag is never
 * returned: in a two-image note that would dress the second in the first's data.
 */
internal fun imetaField(tags: List<List<String>>, url: String, field: String): String? {
    val prefix = "$field "
    for (tag in tags) {
        if (tag.firstOrNull() != "imeta" || tag.size < 2) continue
        val fields = tag.drop(1)
        val tagUrl = fields.firstOrNull { it.startsWith("url ") }?.removePrefix("url ")?.trim()
        if (tagUrl != url) continue
        val value = fields.firstOrNull { it.startsWith(prefix) }?.removePrefix(prefix)?.trim()
        if (!value.isNullOrEmpty()) return value
    }
    return null
}

/**
 * Shapes learned from pictures already decoded: this run's in memory, earlier
 * runs' in [saved]. A `LazyColumn` makes rows again as you scroll, so without
 * this the same picture would start in the wrong box every time.
 */
internal object MediaAspectCache {
    private const val MAX_ENTRIES = 512
    private val ratios = object : LinkedHashMap<String, Float>(64, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Float>?): Boolean =
            size > MAX_ENTRIES
    }

    /** Set once at launch ([open]); null in tests. */
    @Volatile var saved: MediaShapeStore? = null

    /** App start: the saved shapes are read off the main thread, before the feed draws. */
    fun open(cacheDir: File) {
        saved = MediaShapeStore(File(cacheDir, MediaShapeStore.FILE_NAME), CoroutineScope(SupervisorJob() + Dispatchers.IO))
    }

    fun get(url: String): Float? = synchronized(this) { ratios[url] } ?: saved?.get(url)

    fun put(url: String, ratio: Float) {
        if (!isMediaShape(ratio)) return
        synchronized(this) {
            // The same picture decoded at another size, a pixel apart.
            if (ratios[url]?.let { isSameShape(it, ratio) } == true) return
            ratios[url] = ratio
        }
        saved?.put(url, ratio)
    }

    /** Factory Reset: nothing is left in memory or on disk. */
    suspend fun forget() {
        synchronized(this) { ratios.clear() }
        saved?.forget()
    }

    /** Tests: memory only. */
    fun clear() {
        synchronized(this) { ratios.clear() }
        saved = null
    }
}

/** Within a pixel or so of rounding. */
internal fun isSameShape(a: Float, b: Float): Boolean = abs(a / b - 1f) <= 0.01f

/**
 * The best shape known before anything loads: the picture's own, seen earlier,
 * else what the author published, else null.
 */
internal fun knownAspectRatio(tags: List<List<String>>, url: String): Float? =
    MediaAspectCache.get(url) ?: imetaAspectRatio(tags, url)

/**
 * Remembers what [url] looked like when [shown] was drawn for it. Only the file
 * itself says its shape: a photo's small copy may be cut, and a video's poster
 * only settles which way round a clip is ([videoBoxRatio]) until its own frame
 * is seen. [published] is the author's `dim`.
 */
internal fun learnMediaShape(published: Float?, url: String, shown: Any?, ratio: Float) {
    if (shown == url) MediaAspectCache.put(url, ratio)
    else if (isVideoUrl(url) && isMediaShape(ratio) && MediaAspectCache.get(url) == null) {
        videoBoxRatio(published, ratio)?.let { MediaAspectCache.put(url, it) }
    }
}

/**
 * The box one picture keeps while its row is on screen, whatever happens to it:
 * loading, failed, tap to load or drawn. Its shape is the one known when the
 * row was made, or 4:3, in which the picture is then fitted whole.
 */
internal class HeldMediaBox(known: Float?) {
    val ratio: Float = known?.takeIf(::isMediaShape) ?: UNKNOWN_RATIO

    /** Nothing was known: the picture may have another shape than its box. */
    val guessed: Boolean = known == null || !isMediaShape(known)

    /** Where a picture of [picture] (width / height) sits in a [width] by [height] box of this shape; the whole box while unknown. */
    fun pictureSize(width: Float, height: Float, picture: Float?): Pair<Float, Float> =
        if (picture == null || picture <= 0f || !picture.isFinite() || isSameShape(picture, ratio)) width to height
        else minOf(width, height * picture) to minOf(height, width / picture)

    companion object {
        const val UNKNOWN_RATIO = 4f / 3f
    }
}

/**
 * [url]'s box, asked for once: the row keeps it until it is made again or shows
 * another link, and a post open in a threaded feed until it is closed ([OpenPostBoxes]).
 */
@Composable
internal fun rememberHeldMediaBox(url: String, tags: List<List<String>>): HeldMediaBox {
    val open = LocalOpenPostBoxes.current
    return remember(url) {
        open?.getOrPut(url) { HeldMediaBox(knownAspectRatio(tags, url)) } ?: HeldMediaBox(knownAspectRatio(tags, url))
    }
}

/** As wide as offered, at [ratio] but no taller than [maxHeight]: for a picture that is cropped to its box. */
internal fun Modifier.cappedMediaHeight(ratio: Float, maxHeight: Dp): Modifier = layout { measurable, constraints ->
    val width = constraints.maxWidth
    val height = minOf(width / ratio, maxHeight.toPx()).roundToInt()
    val placeable = measurable.measure(Constraints.fixed(width, height))
    layout(width, height) { placeable.place(0, 0) }
}

/**
 * A feed video's shape from a poster or first frame: the author's `dim` while it agrees with it, else
 * the decoded picture. A phone records portrait as landscape pixels plus a rotate-90 flag, and many
 * clients write `dim` from those pixels (1920x1080 for an upright video), so trusting the tag gave
 * a portrait video a landscape box. The decoded poster has the rotation applied.
 */
internal fun videoBoxRatio(hinted: Float?, decoded: Float?): Float? {
    if (hinted != null && decoded != null && isPortrait(hinted) != isPortrait(decoded) &&
        !isSquareish(hinted) && !isSquareish(decoded)
    ) return decoded
    return hinted ?: decoded
}

private fun isPortrait(ratio: Float) = ratio < 1f
private fun isSquareish(ratio: Float) = ratio in 0.95f..1.05f

/**
 * The tallest a portrait video may stand in the feed, in dp: a little over half the screen, so one
 * video never fills it and the note's text and the next note stay in view. Never more than the
 * 600dp a portrait photo gets.
 */
internal fun feedVideoMaxHeightDp(screenHeightDp: Int): Float =
    minOf(600f, screenHeightDp * FEED_VIDEO_MAX_SCREEN_SHARE)

internal const val FEED_VIDEO_MAX_SCREEN_SHARE = 0.6f

/** Width ÷ height as the player shows the picture: its size times the pixel aspect ratio. 0 when not known yet. */
internal fun videoDisplayAspect(width: Int, height: Int, pixelWidthHeightRatio: Float): Float =
    if (width > 0 && height > 0) width * pixelWidthHeightRatio / height else 0f
