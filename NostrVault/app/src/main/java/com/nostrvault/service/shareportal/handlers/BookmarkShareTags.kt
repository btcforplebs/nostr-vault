package com.nostrvault.service.shareportal.handlers

import com.nostrvault.service.PrivateListPart
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.add

/**
 * Save for later: a shared web link as a NIP-51 bookmark (kind 10003, `r` tag), public in the tags or private in the
 * content (a JSON array of tags, NIP-44 encrypted to the account itself). Pure and fixture-tested
 * (bookmark-cases.json); mirrors BookmarkShareTags.swift. It only edits the list the Bookmarks store's merged-list path
 * fetched: every other tag, and every other private entry, goes back as it was.
 */
object BookmarkShareTags {
    const val KIND = 10003

    sealed interface Change {
        /** Already on the list: nothing to sign. */
        data object AlreadyPublic : Change
        data object AlreadyPrivate : Change
        data class PublicTags(val tags: List<List<String>>) : Change
        data class PrivateTags(val tags: List<List<String>>) : Change
    }

    /** The link a share saves: the page's http(s) address, trimmed; null when the share named none. */
    fun url(raw: String?): String? {
        val s = raw?.trim().orEmpty()
        if (s.isEmpty()) return null
        val lower = s.lowercase()
        return s.takeIf { (lower.startsWith("https://") || lower.startsWith("http://")) && s.length > 8 }
    }

    fun has(tags: List<List<String>>, url: String): Boolean = tags.any { it.size >= 2 && it[0] == "r" && it[1].trim() == url }

    /** Adds [url] publicly or privately. A link already saved either way is left alone: saving it publicly would show
     *  a private bookmark to everyone. */
    fun adding(url: String, publicTags: List<List<String>>, privateTags: List<List<String>>, privately: Boolean): Change = when {
        has(privateTags, url) -> Change.AlreadyPrivate
        has(publicTags, url) -> Change.AlreadyPublic
        privately -> Change.PrivateTags(privateTags + listOf(listOf("r", url)))
        else -> Change.PublicTags(publicTags + listOf(listOf("r", url)))
    }

    /** The private part's tags: null when it isn't a JSON array of string arrays, so a part this device can't read is
     *  never written over. Blank is null too: a signer that didn't answer ([PrivateListPart.tags]). */
    fun privateTags(plaintext: String): List<List<String>>? = PrivateListPart.tags(plaintext)

    sealed interface Saved {
        /** What to publish: the public tags and the encrypted content. */
        data class ToPublish(val tags: List<List<String>>, val content: String) : Saved
        data object AlreadyPublic : Saved
        data object AlreadyPrivate : Saved
        /** The private part couldn't be opened: nothing may be published. */
        data object CannotOpen : Saved
        /** The new private part couldn't be encrypted and opened again: nothing may be published. */
        data object CannotSeal : Saved
    }

    /** [url] added to the newest list's [tags] and encrypted [content]. [decrypt] and [encrypt] take the text and
     *  whether it is NIP-04. */
    internal suspend fun saving(
        url: String,
        tags: List<List<String>>,
        content: String,
        privately: Boolean,
        decrypt: suspend (String, Boolean) -> String?,
        encrypt: suspend (String, Boolean) -> String?,
    ): Saved {
        val privateTags = PrivateListPart.open(content, decrypt) ?: return Saved.CannotOpen
        return when (val change = adding(url, tags, privateTags, privately)) {
            Change.AlreadyPublic -> Saved.AlreadyPublic
            Change.AlreadyPrivate -> Saved.AlreadyPrivate
            is Change.PublicTags -> Saved.ToPublish(change.tags, content)
            // To self, in the scheme the part already uses (NIP-44 for a new one), as the mute list path.
            is Change.PrivateTags -> PrivateListPart.sealed(json(change.tags), sealsAsNip04(content), decrypt, encrypt)
                ?.let { Saved.ToPublish(tags, it) } ?: Saved.CannotSeal
        }
    }

    /** Whether a private part is sealed again with NIP-04: when the list's part already is (an `?iv=` in it), as the
     *  mute list path keeps it, so an app that only reads NIP-04 still sees it. Otherwise NIP-44. */
    fun sealsAsNip04(existingContent: String): Boolean = existingContent.contains("?iv=")

    fun json(tags: List<List<String>>): String = buildJsonArray {
        for (t in tags) add(buildJsonArray { for (v in t) add(v) })
    }.toString()
}
