package com.nostrvault.data.model

import com.nostrvault.util.YouTubeLink
import com.nostrvault.util.ZapAmount
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.time.Instant
import java.time.ZoneId

/**
 * One line on the Vault tab's "Recent" list: everything other people did that
 * reached you, newest first, the way a notifications page reads. Likes, zaps
 * and reposts of the same post fold into one line ("Ann and 3 others liked
 * your note"); replies, mentions and quotes each get their own. Pure logic,
 * kept free of Android types so unit tests can pin it. Port of iOS
 * Models/VaultActivity.swift (#506).
 */
data class VaultActivity(
    val id: String,
    val kind: Kind,
    /** Who did it, newest first, each once. */
    val actors: List<String>,
    /** The newest of them, unix seconds. */
    val createdAt: Long,
    /**
     * The note a tap opens: their reply or mention, or your post they liked.
     * Null for follows, which open the profile.
     */
    val openId: String?,
    /**
     * Their words (reply, mention, quote, article title, zap comment), or
     * your post's text when they only reacted to it.
     */
    val preview: String,
    /** Reactions only: the emoji, newest first, each once. */
    val emojis: List<String> = emptyList(),
    /** Reactions only: the NIP-30 images for `:shortcode:` [emojis], by shortcode (first seen wins). */
    val customEmojis: Map<String, com.nostrvault.service.CustomEmoji> = emptyMap(),
    /** Zaps only: the total. */
    val sats: Long = 0,
    /**
     * The pictures and videos (files and YouTube) in the previewed note, in
     * order: theirs for a reply, mention or quote; yours when they only reacted
     * to your post. They show as thumbnails and leave the preview text.
     */
    val media: List<Thumb> = emptyList(),
    /** The previewed note's first link that is not media: it shows as a card and leaves the text. */
    val link: String? = null,
) {
    enum class Kind { REPLY, MENTION, QUOTE, REACTION, REPOST, ZAP, ARTICLE, HIGHLIGHT, FOLLOW }

    /** The event fields the list needs. */
    data class Event(
        val id: String,
        val pubkey: String,
        val kind: Int,
        val createdAt: Long,
        val content: String,
        val tags: List<List<String>>,
        /** The media in [content] and its imeta ([attachments]). They show as thumbnails and leave the preview text. */
        val media: List<Thumb> = emptyList(),
        /** The first non-media link ([attachments]): a card, out of the preview text. */
        val link: String? = null,
    )

    /** What a thumbnail is: a picture, a video file, or a YouTube video. */
    enum class ThumbKind { PICTURE, VIDEO, YOUTUBE }

    /** One thumbnail on a line. [url] is the link as written; [imageUrl] is what the square draws. */
    data class Thumb(val url: String, val kind: ThumbKind) {
        val isVideo: Boolean get() = kind != ThumbKind.PICTURE

        /** A picture or video file draws itself (a video as its frame); YouTube draws its still from the video ID. */
        val imageUrl: String
            get() = if (kind == ThumbKind.YOUTUBE) YouTubeLink.videoId(url)?.let(YouTubeLink::thumbnailUrl) ?: url else url
    }

    /** A note's thumbnails and its card link ([attachments]). */
    data class Attachments(val media: List<Thumb> = emptyList(), val link: String? = null)

    /** A follow from the relay's follower ledger: who, and when (unix seconds). */
    data class Follow(val pubkey: String, val at: Long)

    /**
     * Likes, reposts and plain zaps quote your post; everything else quotes
     * them. Folded zaps ("zap-<post>") carry no words of their own.
     */
    val aboutYourPost: Boolean
        get() = when (kind) {
            Kind.REACTION, Kind.REPOST -> true
            Kind.ZAP -> id.startsWith("zap-")
            else -> false
        }

    companion object {
        const val REACTION_KIND = 7
        const val ZAP_KIND = 9735
        val REPOST_KINDS = setOf(6, 16)

        private val json = Json { ignoreUnknownKeys = true }

        /**
         * How far ahead of this device's clock an event may be dated (the relay
         * refuses the same, haven-go future_events.go). Later is a sender with a
         * wrong clock: its line would top the list, and a refresh asking for
         * "newer than the newest held" would ask for the future and get nothing
         * more, so the Vault froze (Logen 11-02). iOS: VaultActivity.swift.
         */
        const val MAX_FUTURE_SKEW = 600L

        /** A folded line's id: its kind and the post it is about. iOS `foldId`. */
        fun foldId(kind: Kind, target: String): String = "${kind.name.lowercase()}-$target"

        fun nowSeconds(): Long = System.currentTimeMillis() / 1000

        /** Whether an event dated [createdAt] is too far ahead of [now] to keep. */
        fun isFuture(createdAt: Long, now: Long): Boolean = createdAt > now + MAX_FUTURE_SKEW

        /**
         * Whether [createdAt] is outside 0 ... now + [MAX_FUTURE_SKEW]. Anyone
         * can sign any timestamp, and an extreme one (about -9e18) makes
         * Instant.ofEpochSecond throw when the line is drawn. iOS FeedEventTime.isSane.
         */
        fun isOutOfRange(createdAt: Long, now: Long): Boolean = createdAt < 0 || isFuture(createdAt, now)

        /**
         * The `since` of a top-up: a minute before the newest event held, never
         * ahead of now, so a note dated minutes ahead (kept, up to MAX_FUTURE_SKEW)
         * can't hide the notes made meanwhile (Logen 11-14). Null when nothing is held.
         */
        fun refreshSince(newest: Long?, now: Long): Long? = newest?.let { minOf(it, now) - 60 }

        /**
         * Builds the list. [noteKinds] are the kinds the Vault lists (the relay
         * tab's); [isBlocked] drops blocked authors and, for posts that tag
         * you, [isOutside] drops replies from outside your network (the Notes
         * list hides those too). [follows] come from the follower ledger;
         * those on one day (in [zone]) fold into one line.
         *
         * [outsideOnly]: just the posts that tag you from outside your network,
         * the ones the list leaves out (the Vault page's ··· "Outside your
         * web", Logen 2026-11-04). No likes, zaps, reposts or follows.
         *
         * [foldsOutsideLikes] (Logen 2026-11-13 "go all", option A): likes and
         * reposts whose author [isOutside] leave the list for its one "N from
         * outside your web" line ([VaultOutsideFold]), and [outsideOnly] lists
         * them with the outside posts. Zaps and follows are never folded.
         * iOS `build(foldsOutsideLikes:)`.
         */
        fun build(
            events: List<Event>,
            owner: String,
            noteKinds: Set<Int>,
            follows: List<Follow> = emptyList(),
            isBlocked: (String) -> Boolean = { false },
            isOutside: (String) -> Boolean = { false },
            zone: ZoneId = ZoneId.systemDefault(),
            now: Long = nowSeconds(),
            outsideOnly: Boolean = false,
            foldsOutsideLikes: Boolean = false,
        ): List<VaultActivity> {
            if (owner.isEmpty()) return emptyList()

            val myText = HashMap<String, String>()
            val myMedia = HashMap<String, List<Thumb>>()
            val myLink = HashMap<String, String?>()
            for (event in events) {
                if (event.pubkey == owner && event.kind in noteKinds && event.kind !in REPOST_KINDS) {
                    myText.getOrPut(event.id) { preview(event) }
                    myMedia.getOrPut(event.id) { event.media }
                    if (event.id !in myLink) myLink[event.id] = event.link
                }
            }

            val singles = ArrayList<VaultActivity>()
            // Folded lines, by kind and target, in the order first seen.
            val folds = LinkedHashMap<String, Fold>()
            val seen = HashSet<String>()

            fun fold(
                kind: Kind, target: String, actor: String, at: Long, emoji: String? = null, sats: Long = 0,
                custom: com.nostrvault.service.CustomEmoji? = null,
            ) {
                val f = folds.getOrPut(foldId(kind, target)) { Fold(kind, target) }
                f.actors += actor
                f.at = maxOf(f.at, at)
                if (emoji != null) f.emojis += emoji
                if (custom != null) f.customEmojis.putIfAbsent(custom.shortcode, custom)
                f.sats += sats
            }

            // Newest first, so each fold's actor list comes out newest first.
            for (event in events.sortedByDescending { it.createdAt }) {
                if (event.pubkey == owner || isOutOfRange(event.createdAt, now) || !seen.add(event.id)) continue

                val isLike = event.kind == REACTION_KIND || event.kind in REPOST_KINDS
                if (isLike && foldsOutsideLikes) {
                    // Folded likes and reposts: only in the outside list.
                    if (isOutside(event.pubkey) != outsideOnly) continue
                } else if (outsideOnly && (isLike || event.kind == ZAP_KIND)) {
                    continue
                }

                if (event.kind == REACTION_KIND) {
                    if (isBlocked(event.pubkey)) continue
                    val target = firstTag("e", event.tags) ?: continue
                    if (target !in myText) continue
                    fold(
                        Kind.REACTION, target, event.pubkey, event.createdAt, emoji = event.content.ifEmpty { "+" },
                        custom = com.nostrvault.service.CustomEmoji.forReaction(event.content, event.tags),
                    )
                    continue
                }

                if (event.kind == ZAP_KIND) {
                    if (firstTag("p", event.tags) != owner) continue
                    val request = zapRequest(event.tags)
                    val sender = request?.pubkey ?: continue
                    if (sender == owner || isBlocked(sender)) continue
                    val sats = ZapAmount.sats(event.tags)
                    // The note comes from the signed request, as the Zaps list reads it.
                    val target = firstTag("e", request.tags) ?: firstTag("e", event.tags)
                    val comment = request.content.trim()
                    if (target != null && target in myText && comment.isEmpty()) {
                        fold(Kind.ZAP, target, sender, event.createdAt, sats = sats)
                    } else {
                        // A zap with words, or on your profile: its own line.
                        val mine = target?.takeIf { it in myText }
                        singles += VaultActivity(
                            id = event.id, kind = Kind.ZAP, actors = listOf(sender), createdAt = event.createdAt,
                            openId = mine,
                            preview = comment.ifEmpty { mine?.let { myText[it] } ?: "" },
                            sats = sats,
                            media = if (comment.isEmpty()) mine?.let { myMedia[it] }.orEmpty() else emptyList(),
                            link = if (comment.isEmpty()) mine?.let { myLink[it] } else null,
                        )
                    }
                    continue
                }

                if ((event.kind !in noteKinds && event.kind !in REPOST_KINDS) || isBlocked(event.pubkey)) continue

                if (event.kind in REPOST_KINDS) {
                    val target = firstTag("e", event.tags) ?: continue
                    if (target !in myText) continue
                    fold(Kind.REPOST, target, event.pubkey, event.createdAt)
                    continue
                }

                // A quote of your note counts even without a `p` for you (QuoteOfMine).
                val quotesMine = QuoteOfMine.quotes(event.kind, event.tags) { it in myText }
                val tagsYou = quotesMine || event.tags.any { it.size >= 2 && it[0] == "p" && it[1] == owner }
                if (!tagsYou || isOutside(event.pubkey) != outsideOnly) continue

                val kind = when (event.kind) {
                    VaultNoteScope.ARTICLE_KIND -> Kind.ARTICLE
                    VaultNoteScope.HIGHLIGHT_KIND -> Kind.HIGHLIGHT
                    else -> when {
                        quotesMine -> Kind.QUOTE
                        event.tags.any { it.size >= 2 && (it[0] == "e" || it[0] == "E") } -> Kind.REPLY
                        else -> Kind.MENTION
                    }
                }
                singles += VaultActivity(
                    id = event.id, kind = kind, actors = listOf(event.pubkey), createdAt = event.createdAt,
                    openId = event.id, preview = preview(event), media = event.media, link = event.link,
                )
            }

            val folded = folds.map { (key, f) ->
                VaultActivity(
                    id = key, kind = f.kind, actors = f.actors.distinct(), createdAt = f.at,
                    openId = f.target, preview = myText[f.target] ?: "",
                    emojis = f.emojis.distinct(), customEmojis = f.customEmojis, sats = f.sats,
                    media = myMedia[f.target].orEmpty(), link = myLink[f.target],
                )
            }

            // Follows on one day fold into one line, like a notifications page.
            val followLines = if (outsideOnly) emptyList() else follows
                .filter { it.pubkey != owner && !isBlocked(it.pubkey) && !isOutOfRange(it.at, now) }
                .groupBy { Instant.ofEpochSecond(it.at).atZone(zone).toLocalDate() }
                .map { (day, list) ->
                    val sorted = list.sortedByDescending { it.at }
                    VaultActivity(
                        id = "follow-$day", kind = Kind.FOLLOW, actors = sorted.map { it.pubkey }.distinct(),
                        createdAt = sorted.first().at, openId = null, preview = "",
                    )
                }

            return (singles + folded + followLines).sortedWith(
                compareByDescending<VaultActivity> { it.createdAt }.thenBy { it.id },
            )
        }

        /**
         * One line of text for an event: an article's title or summary, else
         * its content with whitespace runs collapsed and the links of its
         * thumbnails and card left out, since those show on their own. A link
         * written with punctuation around it ("pic.jpg," or "(clip.mp4)") leaves too.
         */
        fun preview(event: Event): String {
            if (event.kind == VaultNoteScope.ARTICLE_KIND) {
                firstTag("title", event.tags)?.let { return it }
                firstTag("summary", event.tags)?.let { return it }
            }
            val shown = event.media.mapTo(HashSet()) { it.url }.apply { event.link?.let(::add) }
            return event.content.split(WHITESPACE)
                .filter { it.isNotEmpty() && it !in shown && it.trim(*WRAPPING) !in shown }
                .joinToString(" ")
        }

        /** "Ann", "Ann and Bob", "Ann and 3 others", from the actors' names. */
        fun who(actors: List<String>, name: (String) -> String): String = when (actors.size) {
            0 -> "Someone"
            1 -> name(actors[0])
            2 -> "${name(actors[0])} and ${name(actors[1])}"
            else -> "${name(actors[0])} and ${actors.size - 1} others"
        }

        private val WHITESPACE = Regex("\\s+")
        /** Punctuation a link is often written inside or before: not part of it. */
        private val WRAPPING = charArrayOf('(', ')', '[', ']', '<', '>', '"', '\'', '.', ',', ';', ':', '!', '?')
        private val VIDEO_EXTENSION = Regex("""\.(mp4|mov|webm|m4v|mkv|avi|m3u8)$""", RegexOption.IGNORE_CASE)
        private val AUDIO_EXTENSION = Regex("""\.(mp3|m4a|wav|ogg|aac|flac|opus)$""", RegexOption.IGNORE_CASE)
        /** A Blossom-style file hash in a path: the same file on two hosts (content and imeta mirror) shows once. */
        private val FILE_HASH = Regex("[0-9a-fA-F]{64}")

        private fun path(url: String): String = url.substringBefore('#').substringBefore('?')

        /**
         * A note's thumbnails and card link, found as feed rows find them
         * (FeedNote media and links, content and imeta):
         * - pictures, and video files by extension or an imeta `m video/…` type, each file once;
         * - YouTube links (every shape [YouTubeLink] reads), each video once;
         * - the first other link, for the card. None for an article: its line shows the title.
         * Audio is left alone (no picture to show). iOS: VaultActivity media.
         */
        fun attachments(id: String, pubkey: String, kind: Int, createdAt: Long, content: String, tags: List<List<String>>): Attachments {
            if (!content.contains("http") && tags.none { it.firstOrNull() == "imeta" }) return Attachments()
            val note = FeedNote.fromEvent(id, pubkey, content, tags, createdAt, kind)
            val types = HashMap<String, String>()
            for (tag in tags) {
                if (tag.firstOrNull() != "imeta") continue
                val url = tag.firstOrNull { it.startsWith("url ") }?.removePrefix("url ")?.trim() ?: continue
                tag.firstOrNull { it.startsWith("m ") }?.removePrefix("m ")?.trim()?.lowercase()?.let { types.putIfAbsent(url, it) }
            }
            val seen = HashSet<String>()
            val media = ArrayList<Thumb>()
            for (url in note.mediaURLs) {
                val type = types[url]
                val file = path(url)
                val audio = type?.startsWith("audio/") == true || (type == null && AUDIO_EXTENSION.containsMatchIn(file))
                if (audio) continue
                val video = type?.startsWith("video/") == true ||
                    (type?.startsWith("image/") != true && VIDEO_EXTENSION.containsMatchIn(file))
                if (!seen.add(FILE_HASH.find(file)?.value?.lowercase() ?: url)) continue
                media += Thumb(url, if (video) ThumbKind.VIDEO else ThumbKind.PICTURE)
            }
            var link: String? = null
            for (url in note.linkURLs) {
                val video = YouTubeLink.videoId(url)
                if (video != null) {
                    if (seen.add("youtube:$video")) media += Thumb(url, ThumbKind.YOUTUBE)
                } else if (VIDEO_EXTENSION.containsMatchIn(path(url))) {
                    // A stream playlist (.m3u8) is not feed media, but it is a video, not a page.
                    if (seen.add(url)) media += Thumb(url, ThumbKind.VIDEO)
                } else if (link == null && kind != VaultNoteScope.ARTICLE_KIND) {
                    link = url
                }
            }
            return Attachments(media, link)
        }

        private class Fold(val kind: Kind, val target: String) {
            val actors = ArrayList<String>()
            var at = 0L
            val emojis = ArrayList<String>()
            val customEmojis = LinkedHashMap<String, com.nostrvault.service.CustomEmoji>()
            var sats = 0L
        }

        private class ZapRequest(val pubkey: String, val content: String, val tags: List<List<String>>)

        /** The zap request (kind 9734) a receipt carries in its `description` tag. */
        private fun zapRequest(receiptTags: List<List<String>>): ZapRequest? {
            val description = firstTag("description", receiptTags) ?: return null
            val obj = runCatching { json.parseToJsonElement(description) as? JsonObject }.getOrNull() ?: return null
            val pubkey = (obj["pubkey"] as? JsonPrimitive)?.content?.takeIf { it.isNotEmpty() } ?: return null
            val content = (obj["content"] as? JsonPrimitive)?.content ?: ""
            val tags = (obj["tags"] as? JsonArray)?.mapNotNull { tag ->
                (tag as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.content }
            }.orEmpty()
            return ZapRequest(pubkey, content, tags)
        }

        private fun firstTag(name: String, tags: List<List<String>>): String? =
            tags.firstOrNull { it.size >= 2 && it[0] == name && it[1].isNotEmpty() }?.get(1)
    }
}
