package com.nostrvault.data.podcast

import com.nostrvault.service.PrivateListPart
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonPrimitive
import java.net.URI

/**
 * One show the user subscribed to: an RSS feed (`["url", <feed>]`) or a
 * NIP-F4 show by its own key (`["p", <hex>]`), as NIP-51 kind 10054 holds them.
 * Apple twin: PodcastSubscription in PodcastSubscriptionList.swift.
 */
sealed class PodcastSubscription {
    data class Feed(val url: String) : PodcastSubscription()
    data class Show(val pubkey: String) : PodcastSubscription()

    val tag: List<String>
        get() = when (this) {
            is Feed -> listOf("url", url)
            is Show -> listOf("p", pubkey)
        }

    /** Two spellings of one feed (scheme or host case, a trailing slash) are the same subscription. */
    val key: String
        get() = when (this) {
            is Feed -> "url:" + feedKey(url)
            is Show -> "p:" + pubkey.lowercase()
        }

    val id: String get() = key

    companion object {
        /** Reads a list item; null for any other tag (kept as it was). */
        fun fromTag(tag: List<String>): PodcastSubscription? {
            if (tag.size < 2) return null
            return when (tag[0]) {
                "url" -> feedUrl(tag[1])?.let { Feed(it) }
                "p" -> tag[1].lowercase().takeIf { PodcastDiscoveryIndex.isHexKey(it) }?.let { Show(it) }
                else -> null
            }
        }

        /**
         * A pasted or listed link as a feed URL: http(s) with a host. `feed:`
         * and `itpc:`/`pcast:` links (podcast-app links to a feed) become https.
         */
        fun feedUrl(raw: String): String? {
            var s = raw.trim()
            for (prefix in listOf("feed://", "itpc://", "pcast://", "podcast://")) {
                if (s.lowercase().startsWith(prefix)) s = "https://" + s.substring(prefix.length)
            }
            if (s.lowercase().startsWith("feed:") && !s.lowercase().startsWith("feed://")) s = s.substring("feed:".length)
            return PodcastDiscoveryIndex.httpUrl(s)
        }

        fun feedKey(url: String): String {
            val t = url.trim()
            val uri = runCatching { URI(t) }.getOrNull() ?: return t
            val scheme = uri.scheme ?: return t.trimEnd('/')
            val host = uri.rawAuthority ?: return t.trimEnd('/')
            // Only the scheme and host change case; the path is the publisher's.
            val rest = t.substring(t.indexOf(host, scheme.length) + host.length)
            return (scheme.lowercase() + "://" + host.lowercase() + rest).trimEnd('/')
        }
    }
}

/**
 * The user's kind 10054 "Favorite podcasts", split the NIP-51 way: public
 * tags anyone can read, and private items NIP-44-encrypted to the user's own
 * key in `content`. Private is the default (Logen 2026-12-01, call C); "Share
 * my shows" moves every item into the public tags, and turning it off moves
 * them back. Tags this app doesn't know stay where they were.
 * Apple twin: PodcastSubscriptionList.swift.
 */
data class PodcastSubscriptionList(
    val publicItems: List<PodcastSubscription> = emptyList(),
    val privateItems: List<PodcastSubscription> = emptyList(),
    val otherPublicTags: List<List<String>> = emptyList(),
    val otherPrivateTags: List<List<String>> = emptyList(),
) {
    /** Public first, then private, each once. */
    val all: List<PodcastSubscription> get() = publicItems + privateItems
    val isEmpty: Boolean get() = publicItems.isEmpty() && privateItems.isEmpty()

    fun contains(item: PodcastSubscription): Boolean = all.any { it.key == item.key }

    /**
     * Whether "Share my shows" is on. Any public item means shows are visible
     * (say a list another app made public). An empty list has nothing to
     * show; the device's last choice stands.
     */
    fun isShared(whenEmpty: Boolean): Boolean = when {
        publicItems.isNotEmpty() -> true
        privateItems.isNotEmpty() -> false
        else -> whenEmpty
    }

    fun add(item: PodcastSubscription, shared: Boolean): PodcastSubscriptionList = when {
        contains(item) -> this
        shared -> copy(publicItems = publicItems + item)
        else -> copy(privateItems = privateItems + item)
    }

    fun remove(item: PodcastSubscription): PodcastSubscriptionList =
        copy(publicItems = publicItems.filter { it.key != item.key }, privateItems = privateItems.filter { it.key != item.key })

    fun setShared(on: Boolean): PodcastSubscriptionList =
        if (on) copy(publicItems = publicItems + privateItems, privateItems = emptyList())
        else copy(privateItems = publicItems + privateItems, publicItems = emptyList())

    val publicTags: List<List<String>> get() = otherPublicTags + publicItems.map { it.tag }
    val privateTagList: List<List<String>> get() = otherPrivateTags + privateItems.map { it.tag }

    /** The text to encrypt into `content`; null when there is nothing private (empty `content`). */
    val privatePlaintext: String?
        get() {
            val tags = privateTagList
            if (tags.isEmpty()) return null
            return JsonArray(tags.map { t -> JsonArray(t.map(::JsonPrimitive)) }).toString()
        }

    sealed class Change {
        data class Add(val item: PodcastSubscription) : Change()
        data class Remove(val item: PodcastSubscription) : Change()
        data class Share(val on: Boolean) : Change()
    }

    /**
     * What a write publishes after a change, built on the newest list.
     * [keepContent] is true when the private part didn't change, so the old
     * ciphertext goes back as it was.
     */
    data class Edit(val list: PodcastSubscriptionList, val shared: Boolean, val keepContent: Boolean)

    companion object {
        const val KIND = 10054

        /**
         * [privateTags] is the decrypted `content` already read as a tag array
         * ([privateTags]); null when the event has no private part.
         */
        fun read(tags: List<List<String>>, privateTags: List<List<String>>?): PodcastSubscriptionList {
            val publicItems = mutableListOf<PodcastSubscription>()
            val privateItems = mutableListOf<PodcastSubscription>()
            val otherPublic = mutableListOf<List<String>>()
            val otherPrivate = mutableListOf<List<String>>()
            val seen = HashSet<String>()
            for (tag in tags) {
                val item = PodcastSubscription.fromTag(tag)
                if (item == null) otherPublic.add(tag) else if (seen.add(item.key)) publicItems.add(item)
            }
            for (tag in privateTags.orEmpty()) {
                val item = PodcastSubscription.fromTag(tag)
                if (item == null) otherPrivate.add(tag) else if (seen.add(item.key)) privateItems.add(item)
            }
            return PodcastSubscriptionList(publicItems, privateItems, otherPublic, otherPrivate)
        }

        /**
         * NIP-51's private part: a JSON array of tags. Anything else is null, so a write never replaces a private
         * part it couldn't read. Blank is null too: a signer that didn't answer ([PrivateListPart.tags]).
         */
        fun privateTags(plaintext: String): List<List<String>>? = PrivateListPart.tags(plaintext)

        fun edit(
            tags: List<List<String>>,
            privateTags: List<List<String>>?,
            change: Change,
            shareWhenEmpty: Boolean,
        ): Edit {
            var list = read(tags, privateTags)
            val before = list.privateTagList
            var shared = list.isShared(shareWhenEmpty)
            list = when (change) {
                is Change.Add -> list.add(change.item, shared)
                is Change.Remove -> list.remove(change.item)
                is Change.Share -> {
                    shared = change.on
                    list.setShared(change.on)
                }
            }
            return Edit(list, shared, keepContent = list.privateTagList == before)
        }

        /** [change] made to the newest list's [tags] and encrypted [content]. [decrypt] and [encrypt] take the text
         *  and whether it is NIP-04. */
        internal suspend fun rewritten(
            tags: List<List<String>>,
            content: String,
            change: Change,
            shareWhenEmpty: Boolean,
            decrypt: suspend (String, Boolean) -> String?,
            encrypt: suspend (String, Boolean) -> String?,
        ): Rewrite {
            val held = PrivateListPart.open(content, decrypt) ?: return Rewrite.CannotOpen
            val edit = edit(tags, held, change, shareWhenEmpty)
            if (edit.keepContent) return Rewrite.ToPublish(edit.list.publicTags, content)
            val plain = edit.list.privatePlaintext ?: return Rewrite.ToPublish(edit.list.publicTags, "")
            val sealed = PrivateListPart.sealed(plain, nip04 = false, decrypt, encrypt) ?: return Rewrite.CannotSeal
            return Rewrite.ToPublish(edit.list.publicTags, sealed)
        }
    }

    sealed interface Rewrite {
        /** What to publish: the public tags and the encrypted content. */
        data class ToPublish(val tags: List<List<String>>, val content: String) : Rewrite
        /** The private part couldn't be opened: nothing may be published. */
        data object CannotOpen : Rewrite
        /** The new private part couldn't be encrypted and opened again: nothing may be published. */
        data object CannotSeal : Rewrite
    }
}
