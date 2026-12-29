package com.nostrvault.util

import java.text.Normalizer
import java.util.Locale

/**
 * Text as search compares it: no case and no accents, so "zoe" finds Zoë and
 * "sao paulo" finds São Paulo. Only the Latin, Greek and Cyrillic accents go
 * (U+0300 to U+036F): the marks that make か into が, or build a Hangul
 * syllable, are part of the letter there.
 */
object SearchFold {
    fun fold(text: String): String {
        // Most text is plain ASCII, and this runs over thousands of notes per search.
        if (text.all { it.code < 0x80 }) return text.lowercase(Locale.ROOT)
        val apart = Normalizer.normalize(text, Normalizer.Form.NFKD)
        val bare = buildString(apart.length) { for (c in apart) if (c !in '\u0300'..'\u036f') append(c) }
        return Normalizer.normalize(bare, Normalizer.Form.NFKC).lowercase(Locale.ROOT)
    }
}
