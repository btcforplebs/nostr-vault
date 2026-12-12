package com.nostrvault.data.model

/**
 * What a note's NIP-92 `imeta` tag says about one media URL before any byte of
 * it downloads. The media engine reads [bytes] for its size rules and
 * [smallCopy] for the small copy ([MediaPolicy]; Logen 677c419b: only imeta
 * `thumb`/`image`, else the original). Apple twin: `MediaHints.swift`.
 */
data class MediaHint(
    /** imeta `m`. */
    val mime: String? = null,
    /** imeta `size`: the file's byte count. */
    val bytes: Long? = null,
    /** imeta `dim` as width / height. */
    val aspect: Float? = null,
    /** imeta `thumb`: a small copy of the picture (NIP-92/94). */
    val thumb: String? = null,
    /** imeta `image`: a preview picture (a video's poster, or a photo's preview). */
    val image: String? = null,
    /** imeta `x`: the file's sha256, lowercased. */
    val sha256: String? = null,
    val blurhash: String? = null,
) {
    /** The host's small copy of a photo: `thumb`, else `image`. Never a resize service. */
    val smallCopy: String? get() = thumb ?: image

    /** A video's still published with the note: `image`, else `thumb`. */
    val poster: String? get() = image ?: thumb

    companion object {
        private val EMPTY = MediaHint()

        /**
         * The hint for [url] from [tags], or null when no `imeta` tag names
         * it. A field from another URL's tag is never used: in a two-image
         * note that would dress the second in the first's data.
         */
        fun of(tags: List<List<String>>, url: String): MediaHint? {
            for (tag in tags) {
                if (tag.firstOrNull() != "imeta" || tag.size < 2) continue
                val fields = tag.drop(1)
                val tagUrl = fields.firstOrNull { it.startsWith("url ") }?.removePrefix("url ")?.trim()
                if (tagUrl != url) continue
                val hint = parse(fields)
                if (hint != EMPTY) return hint
            }
            return null
        }

        private fun parse(fields: List<String>): MediaHint {
            var hint = EMPTY
            for (field in fields) {
                val space = field.indexOf(' ')
                if (space <= 0) continue
                val value = field.substring(space + 1).trim()
                if (value.isEmpty()) continue
                hint = when (field.substring(0, space)) {
                    "m" -> if (hint.mime == null) hint.copy(mime = value) else hint
                    "size" -> value.toLongOrNull()?.takeIf { it > 0 && hint.bytes == null }?.let { hint.copy(bytes = it) } ?: hint
                    "dim" -> if (hint.aspect == null) hint.copy(aspect = aspectOf(value)) else hint
                    "thumb" -> if (hint.thumb == null) hint.copy(thumb = webUrl(value)) else hint
                    "image" -> if (hint.image == null) hint.copy(image = webUrl(value)) else hint
                    "x" -> if (hint.sha256 == null && isSha256(value)) hint.copy(sha256 = value.lowercase()) else hint
                    "blurhash" -> if (hint.blurhash == null) hint.copy(blurhash = value) else hint
                    else -> hint
                }
            }
            return hint
        }

        private fun aspectOf(dim: String): Float? {
            val parts = dim.split('x', 'X')
            if (parts.size != 2) return null
            val w = parts[0].trim().toFloatOrNull() ?: return null
            val h = parts[1].trim().toFloatOrNull() ?: return null
            return if (w > 0f && h > 0f) w / h else null
        }

        /** Only http(s) small copies count; a `thumb` on another scheme is ignored. */
        private fun webUrl(value: String): String? =
            value.takeIf { it.startsWith("https://", ignoreCase = true) || it.startsWith("http://", ignoreCase = true) }

        private fun isSha256(value: String): Boolean =
            value.length == 64 && value.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }
    }
}
