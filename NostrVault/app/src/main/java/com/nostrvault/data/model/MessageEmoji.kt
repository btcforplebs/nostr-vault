package com.nostrvault.data.model

import com.nostrvault.service.CustomEmoji

/** The custom emoji of a chat message (NIP-30), kept with it from its `emoji` tags. */
object MessageEmoji {
    /** At most this many pictures in one message; the rest stay `:name:`. */
    const val MAX_PICTURES = 100

    /** Those [content] uses, as many as a post may draw. */
    fun of(content: String, tags: List<List<String>>): List<CustomEmoji> {
        if (':' !in content) return emptyList()
        return CustomEmoji.fromTags(tags).values.filter { it.content in content }.take(CustomEmoji.MAX_DRAWN_PER_EVENT)
    }

    /**
     * [text] cut where a picture goes. Only an emoji in [here], whose picture
     * this device already has, becomes one; [drawn] were used before this text.
     */
    fun runs(text: String, emoji: List<CustomEmoji>, here: Set<String>, drawn: Int = 0): List<CustomEmoji.Segment> {
        val shown = emoji.filter { it.url in here }.associateBy { it.shortcode }
        var left = MAX_PICTURES - drawn
        return CustomEmoji.segments(text, shown).map {
            if (it is CustomEmoji.Segment.Emoji && left-- <= 0) CustomEmoji.Segment.Text(it.emoji.content) else it
        }
    }
}
