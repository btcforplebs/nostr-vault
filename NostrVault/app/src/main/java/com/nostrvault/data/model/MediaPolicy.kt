package com.nostrvault.data.model

import java.util.Locale

/**
 * What each photo and video may load (NV 3.5 media engine). Pure rules: the
 * same rows as Apple `MediaPolicy.swift` and web `net/media-policy.js`. The
 * shared table and the test vectors live in `docs/media-engine-rules.md`, and
 * `MediaPolicyTest` reads them from there.
 *
 * Logen's answers (84f52f3e, 677c419b):
 * 1. Photos load as they always have unless Low data is on. A grid tile uses
 *    the host's small copy (imeta `thumb`, else `image`) when there is one.
 *    Never use a resize service.
 * 2. In Low data a photo uses the small copy. Without one, a photo over 5 MB
 *    waits for a tap and shows its size.
 * 3. A video never plays by itself. Up to 10 MB it loads ahead and plays on a
 *    tap. Over 10 MB, or of unknown size, its still shows (read by byte
 *    range) and nothing more is read until a tap. In Low data, only the still.
 * 4. Avatars stay as they are. Banners and link-card pictures: none in Low data.
 */
object MediaPolicy {
    /** In Low data a photo over this waits for a tap (Logen 84f52f3e: 5 MB). */
    const val LOW_DATA_PHOTO_CAP: Long = 5_000_000

    /** A video up to this loads ahead (it plays on a tap); a bigger one waits. */
    const val VIDEO_PRELOAD_CAP: Long = 10_000_000

    // ── Low data switch ─────────────────────────────────────────────

    /**
     * Settings › Feed › Low Data. Auto follows Android: Low data is on while
     * the network is metered or Data Saver is on. On and Off override that.
     */
    enum class LowDataMode(val raw: String) {
        AUTO("auto"), ON("on"), OFF("off");

        companion object {
            /** A saved value; anything unknown reads as Auto. */
            fun normalized(raw: String?): LowDataMode = entries.firstOrNull { it.raw == raw } ?: AUTO
        }
    }

    fun lowDataOn(mode: LowDataMode, constrained: Boolean): Boolean = when (mode) {
        LowDataMode.ON -> true
        LowDataMode.OFF -> false
        LowDataMode.AUTO -> constrained
    }

    // ── Photos ──────────────────────────────────────────────────────

    enum class PhotoPurpose {
        /** A photo in the feed, a note or a profile post. */
        FEED,
        /** A small tile: Media tab, profile grid, group grid. */
        GRID,
        /** A photo in a chat (group or DM). */
        CHAT,
        /** Full size, after a tap. Always the original. */
        FULL,
    }

    enum class PhotoSource {
        /** The host's small copy (imeta `thumb`, else `image`). */
        SMALL,
        /** The file itself. */
        ORIGINAL,
        /** Nothing until a tap; the placeholder shows the size. */
        TAP,
    }

    /**
     * Where a photo comes from. [bytes]: the original's size when known (imeta
     * or HEAD). [hasSmall]: the note names a small copy.
     */
    fun photoSource(
        purpose: PhotoPurpose,
        bytes: Long?,
        hasSmall: Boolean,
        lowData: Boolean,
        tapped: Boolean = false,
    ): PhotoSource {
        if (purpose == PhotoPurpose.FULL || tapped) return PhotoSource.ORIGINAL
        if (!lowData) return if (hasSmall && purpose == PhotoPurpose.GRID) PhotoSource.SMALL else PhotoSource.ORIGINAL
        if (hasSmall) return PhotoSource.SMALL
        if (bytes != null && bytes > LOW_DATA_PHOTO_CAP) return PhotoSource.TAP
        return PhotoSource.ORIGINAL
    }

    /**
     * In Low data, an original shown before a tap stops reading at the cap
     * and turns into a tap (its imeta size can be missing or wrong). A
     * full-size view or a tapped photo reads it all. 0 means no cap.
     */
    fun photoReadCap(purpose: PhotoPurpose, source: PhotoSource, lowData: Boolean, tapped: Boolean = false): Long =
        if (source == PhotoSource.ORIGINAL && lowData && purpose != PhotoPurpose.FULL && !tapped) LOW_DATA_PHOTO_CAP else 0

    // ── Videos ──────────────────────────────────────────────────────

    enum class VideoPlan {
        /** Load the clip ahead (it is small); it plays on a tap. */
        PRELOAD,
        /** Show its still, read by byte range; nothing more until a tap. */
        STILL_THEN_TAP,
        /**
         * Low data: the poster or a frame already on the phone, else a glyph.
         * Nothing is read from the clip until a tap.
         */
        STILL_ONLY,
    }

    fun videoPlan(bytes: Long?, lowData: Boolean): VideoPlan {
        if (lowData) return VideoPlan.STILL_ONLY
        if (bytes == null || bytes <= 0 || bytes > VIDEO_PRELOAD_CAP) return VideoPlan.STILL_THEN_TAP
        return VideoPlan.PRELOAD
    }

    /** Videos never play by themselves (Logen 84f52f3e). Every player checks this. */
    const val VIDEOS_AUTOPLAY = false

    // ── Banners and link cards ──────────────────────────────────────

    /** A banner or a link card's picture loads, except in Low data. */
    fun loadsDecor(lowData: Boolean): Boolean = !lowData

    // ── Labels ──────────────────────────────────────────────────────

    /** "6.2 MB" for the tap-to-load box (1 MB = 1,000,000 bytes); null when unknown. */
    fun sizeLabel(bytes: Long?): String? {
        if (bytes == null || bytes <= 0) return null
        return when {
            bytes >= 1_000_000_000 -> String.format(Locale.US, "%.1f GB", bytes / 1e9)
            bytes >= 1_000_000 -> String.format(Locale.US, "%.1f MB", bytes / 1e6)
            bytes >= 1_000 -> "${bytes / 1_000} KB"
            else -> "$bytes bytes"
        }
    }
}
