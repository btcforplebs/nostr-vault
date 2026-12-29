package com.nostrvault.data.model

import com.nostrvault.service.DMFile
import com.nostrvault.ui.components.MessageMentions
import com.nostrvault.ui.screens.dm.DMAttachment

/**
 * A chat message in one line of words, for the places that have only a line:
 * the Messages list, a quoted reply, a notification. A link says what it is
 * ("Article", "Post", "Photo", @Name) and never shows its code. A name shows
 * only when this device already knows it; nothing is fetched for one.
 */
object MessageLine {
    /** A longer message is cut before it is read; a line shows far less. */
    private const val READ_LIMIT = 4_000

    /** A reply from another app: the code of the message it answers, on a line of its own above the words. */
    private val LEADING_CODE = Regex("""^nostr:(?:note|nevent)1[a-z0-9]+[ \t]*\n\s*(?=\S)""", RegexOption.IGNORE_CASE)
    private val SPACE = Regex("""\s+""")

    /**
     * [firstLine]: only the message's first line. [typed]: the links its
     * `imeta` tags say are photos (false) or videos (true). Empty only for a
     * message with nothing in it.
     */
    fun of(
        content: String,
        profiles: Map<String, FeedProfile> = emptyMap(),
        typed: Map<String, Boolean> = emptyMap(),
        firstLine: Boolean = false,
    ): String {
        val text = content.trim().take(READ_LIMIT).replace(LEADING_CODE, "")
        val parts = DMAttachment.split(text, withVideos = true, typed = typed)
        val shown = if (firstLine) parts.text.trim().lineSequence().first() else parts.text
        val words = MessageLinks.tokens(shown).joinToString("") { word(it, profiles) }.replace(SPACE, " ").trim()
        return words.ifEmpty {
            when {
                parts.images.isNotEmpty() -> "Photo"
                parts.videos.isNotEmpty() -> "Video"
                else -> parts.files.firstOrNull()?.let(DMFile::label).orEmpty()
            }
        }
    }

    private fun word(token: MessageLinks.Token, profiles: Map<String, FeedProfile>): String = when (token) {
        is MessageLinks.Token.Text -> token.text
        is MessageLinks.Token.Person -> MessageMentions.label(token, profiles)
        is MessageLinks.Token.Post -> token.ref.label
        is MessageLinks.Token.Group -> "Group"
        is MessageLinks.Token.Audio -> "Audio"
        is MessageLinks.Token.Invoice -> "Lightning invoice"
        is MessageLinks.Token.Cashu -> "Cashu token"
        is MessageLinks.Token.Unreadable -> "Nostr link"
        // A page whose address holds a code (njump.me/nevent1…) is named by its site.
        is MessageLinks.Token.Web ->
            if (!MessageLinks.hasCode(token.url)) token.url
            else token.url.substringAfter("://").substringBefore('/').substringBefore('?').substringBefore('#').removePrefix("www.")
                .takeUnless(MessageLinks::hasCode) ?: "Nostr link"
    }
}
