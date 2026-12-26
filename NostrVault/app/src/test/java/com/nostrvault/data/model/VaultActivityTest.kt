package com.nostrvault.data.model

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.ZoneOffset

/** The Vault tab's "Recent" list: what others did that reached you. Mirrors iOS VaultActivityTests (#506). */
class VaultActivityTest {
    private val me = "a".repeat(64)
    private val ann = "b".repeat(64)
    private val bob = "c".repeat(64)
    private val cat = "d".repeat(64)
    private val noteKinds = setOf(1, 6, 30023, 1111, 9802, 1068)

    private fun event(
        id: String, pubkey: String, kind: Int = 1, at: Long,
        content: String = "", tags: List<List<String>> = emptyList(),
    ) = VaultActivity.Event(id, pubkey, kind, at, content, tags)

    private fun zapReceipt(
        id: String, from: String, on: String?, sats: Long, at: Long, comment: String = "",
    ): VaultActivity.Event {
        val requestTags = buildList {
            add(listOf("p", me))
            add(listOf("amount", "${sats * 1000}"))
            if (on != null) add(listOf("e", on))
        }
        val request = JsonObject(
            mapOf(
                "pubkey" to JsonPrimitive(from),
                "content" to JsonPrimitive(comment),
                "kind" to JsonPrimitive(9734),
                "tags" to JsonArray(requestTags.map { tag -> JsonArray(tag.map { JsonPrimitive(it) }) }),
            ),
        )
        val tags = buildList {
            add(listOf("p", me))
            add(listOf("description", request.toString()))
            if (on != null) add(listOf("e", on))
        }
        return event(id, "lnurlprovider", kind = 9735, at = at, tags = tags)
    }

    private fun build(
        events: List<VaultActivity.Event>,
        follows: List<VaultActivity.Follow> = emptyList(),
        isBlocked: (String) -> Boolean = { false },
        isOutside: (String) -> Boolean = { false },
    ) = VaultActivity.build(events, me, noteKinds, follows, isBlocked, isOutside, zone = ZoneOffset.UTC)

    /** An event as the list's parser makes it: media and the card link found in content and imeta. */
    private fun withPictures(id: String, pubkey: String, kind: Int = 1, at: Long, content: String,
                             tags: List<List<String>> = emptyList()): VaultActivity.Event {
        val found = VaultActivity.attachments(id, pubkey, kind, at, content, tags)
        return VaultActivity.Event(id, pubkey, kind, at, content, tags, found.media, found.link)
    }

    private fun found(content: String, tags: List<List<String>> = emptyList(), kind: Int = 1) =
        VaultActivity.attachments("x", ann, kind, 1, content, tags)

    private fun pic(url: String) = VaultActivity.Thumb(url, VaultActivity.ThumbKind.PICTURE)
    private fun video(url: String) = VaultActivity.Thumb(url, VaultActivity.ThumbKind.VIDEO)
    private fun youtube(url: String) = VaultActivity.Thumb(url, VaultActivity.ThumbKind.YOUTUBE)

    @Test fun `picture links leave the preview and ride along on the line`() {
        val pic = "https://i.example.com/cat.jpg"
        val page = "https://example.com/story"
        val lines = build(listOf(
            withPictures("m1", ann, at = 100, content = "look $pic at this $page", tags = listOf(listOf("p", me))),
        ))
        assertEquals("look at this", lines.single().preview)
        assertEquals(listOf(pic(pic)), lines.single().media)
        assertEquals(page, lines.single().link)
    }

    @Test fun `a like of your post carries your post's pictures and link`() {
        val pic = "https://i.example.com/sunset.png"
        val page = "https://example.com/story"
        val lines = build(listOf(
            withPictures("post", me, at = 100, content = "sunset $pic $page"),
            event("r1", ann, kind = 7, at = 110, content = "+", tags = listOf(listOf("e", "post"), listOf("p", me))),
        ))
        assertEquals("sunset", lines.single().preview)
        assertEquals(listOf(pic(pic)), lines.single().media)
        assertEquals(page, lines.single().link)
    }

    @Test fun `an imeta image type counts without an extension`() {
        val pic = "https://blossom.example.com/abc123"
        val tags = listOf(listOf("imeta", "url $pic", "m image/webp"))
        assertEquals(listOf(pic(pic)), found("hi $pic", tags).media)
        // Without imeta it is a web link: the card, not a thumbnail.
        assertEquals(VaultActivity.Attachments(emptyList(), pic), found("hi $pic"))
    }

    @Test fun `video files are thumbnails, query string or not`() {
        val mp4 = "https://blossom.example.com/clip.mp4"
        val mov = "https://cdn.example.com/a.MOV?token=1"
        val webm = "https://cdn.example.com/b.webm"
        val m3u8 = "https://live.example.com/stream/index.m3u8"
        assertEquals(listOf(video(mp4), video(mov), video(webm), video(m3u8)), found("$mp4 $mov $webm $m3u8").media)
        assertEquals(null, found("$mp4 $mov $webm $m3u8").link)
    }

    @Test fun `every YouTube shape is a video thumbnail, each video once, and the next link is the card`() {
        val shapes = listOf(
            "https://www.youtube.com/watch?v=gGaOMT677TM",
            "https://youtu.be/dQw4w9WgXcQ",
            "https://www.youtube.com/shorts/aaaaaaaaaaa",
            "https://m.youtube.com/watch?v=bbbbbbbbbbb",
            "https://music.youtube.com/watch?v=ccccccccccc",
            "https://youtu.be/gGaOMT677TM?t=30",
        )
        val page = "https://example.com/story"
        val got = found(shapes.joinToString(" ") + " $page")
        assertEquals(shapes.dropLast(1).map(::youtube), got.media)
        assertEquals(page, got.link)
        assertEquals("https://i.ytimg.com/vi/gGaOMT677TM/hqdefault.jpg", got.media.first().imageUrl)
    }

    @Test fun `a YouTube line keeps its words and loses its link`() {
        val yt = "https://www.youtube.com/watch?v=gGaOMT677TM"
        val lines = build(listOf(
            withPictures("m1", ann, at = 100, content = "$yt human-blading did it better", tags = listOf(listOf("p", me))),
        ))
        assertEquals("human-blading did it better", lines.single().preview)
        assertEquals(listOf(youtube(yt)), lines.single().media)
    }

    @Test fun `imeta-only media shows, and a file in content and imeta shows once`() {
        val hash = "363e" + "a".repeat(56) + "35cf"
        val inText = "https://blossom.jumble.social/$hash.mp4"
        val mirror = "https://mirror.example.com/$hash.mp4"
        val onlyImeta = "https://cdn.example.com/$hash"
        val other = "https://cdn.example.com/" + "b".repeat(64)
        val tags = listOf(
            listOf("imeta", "url $mirror", "m video/mp4"),
            listOf("imeta", "url $other", "m video/mp4"),
        )
        assertEquals(listOf(video(inText), video(other)), found("look $inText", tags).media)
        assertEquals(listOf(video(onlyImeta)), found("", listOf(listOf("imeta", "url $onlyImeta", "m video/mp4"))).media)
    }

    @Test fun `audio is not a thumbnail`() {
        assertEquals(emptyList<VaultActivity.Thumb>(), found("song https://cdn.example.com/a.mp3").media)
    }

    @Test fun `a link with punctuation around it leaves the words too`() {
        val pic = "https://i.example.com/pic.jpg"
        val gif = "https://i.example.com/fun.gif"
        val lines = build(listOf(
            withPictures("m1", ann, at = 100, content = "see $pic, and ($gif). nice", tags = listOf(listOf("p", me))),
        ))
        assertEquals("see and nice", lines.single().preview)
        assertEquals(listOf(pic(pic), pic(gif)), lines.single().media)
    }

    @Test fun `an article line has no link card`() {
        assertEquals(null, found("read https://example.com/story", kind = VaultNoteScope.ARTICLE_KIND).link)
    }

    @Test fun `likes on one post fold into one line, newest actor first`() {
        val lines = build(
            listOf(
                event("post", me, at = 100, content = "my   post\ntext"),
                event("r1", ann, kind = 7, at = 110, content = "+", tags = listOf(listOf("e", "post"), listOf("p", me))),
                event("r2", bob, kind = 7, at = 130, content = "🔥", tags = listOf(listOf("e", "post"), listOf("p", me))),
                event("r3", ann, kind = 7, at = 120, content = "+", tags = listOf(listOf("e", "post"), listOf("p", me))),
            ),
        )
        assertEquals(1, lines.size)
        val line = lines[0]
        assertEquals(VaultActivity.Kind.REACTION, line.kind)
        assertEquals(listOf(bob, ann), line.actors)
        assertEquals(130L, line.createdAt)
        assertEquals("post", line.openId)
        assertEquals("my post text", line.preview)
        assertEquals(listOf("🔥", "+"), line.emojis)
        assertTrue(line.aboutYourPost)
    }

    @Test fun `a custom emoji reaction keeps its image for the row`() {
        val url = "https://x.example/pepe.png"
        val lines = build(
            listOf(
                event("post", me, at = 100, content = "hi"),
                event("r1", ann, kind = 7, at = 110, content = ":pepe:",
                    tags = listOf(listOf("e", "post"), listOf("p", me), listOf("emoji", "pepe", url))),
                event("r2", bob, kind = 7, at = 120, content = ":untagged:", tags = listOf(listOf("e", "post"))),
            ),
        )
        val line = lines.single()
        assertEquals(listOf(":untagged:", ":pepe:"), line.emojis)
        assertEquals(mapOf("pepe" to com.nostrvault.service.CustomEmoji("pepe", url)), line.customEmojis)
        // The row's words keep the shortcode it can draw; text with no image is a like.
        assertEquals(
            "❤️:pepe:",
            com.nostrvault.ui.components.reactionEmojiSummary(line.emojis, limit = 3, customShortcodes = line.customEmojis.keys),
        )
        assertEquals("❤️", com.nostrvault.ui.components.reactionEmojiSummary(line.emojis, limit = 3))
    }

    @Test fun `reactions to someone else's post are not yours`() {
        val lines = build(
            listOf(
                event("theirs", ann, at = 100),
                event("r1", bob, kind = 7, at = 110, tags = listOf(listOf("e", "theirs"), listOf("p", ann))),
            ),
        )
        assertTrue(lines.isEmpty())
    }

    /** Quotes that don't tag you (noStrudel q, Primal mention-e) still read "quoted your note". */
    @Test fun `quotes of your note without a p tag get a quote line`() {
        val lines = build(
            listOf(
                event("post", me, at = 100, content = "hello"),
                event("theirs", bob, at = 101, content = "bob's"),
                event("q-only", ann, at = 110, content = "look", tags = listOf(listOf("q", "post"))),
                event("mention-e", bob, at = 120, content = "see", tags = listOf(listOf("e", "post", "", "mention"))),
                event("mention-e-p", cat, at = 125, content = "see too", tags = listOf(listOf("e", "post", "", "mention"), listOf("p", me))),
                event("reply-no-p", cat, at = 130, content = "hi", tags = listOf(listOf("e", "post", "", "root"))),
                event("other-quote", ann, at = 140, content = "x", tags = listOf(listOf("q", "theirs"))),
            ),
        )
        assertEquals(listOf("mention-e-p", "mention-e", "q-only"), lines.map { it.id })
        assertTrue(lines.all { it.kind == VaultActivity.Kind.QUOTE })
    }

    @Test fun `QuoteOfMine reads q and mention e tags only`() {
        val tags = listOf(listOf("q", "a"), listOf("e", "b", "", "mention"), listOf("e", "c", "", "root"), listOf("e", "d"), listOf("p", me))
        assertEquals(listOf("a", "b"), QuoteOfMine.quotedIds(1, tags))
        assertEquals(listOf("a"), QuoteOfMine.quotedIds(1111, tags))
        assertTrue(QuoteOfMine.quotes(1, tags) { it == "b" })
        assertTrue(!QuoteOfMine.quotes(1, tags) { it == "c" })
    }

    @Test fun `replies, mentions and quotes each get a line, newest first`() {
        val lines = build(
            listOf(
                event("post", me, at = 100, content = "hello"),
                event("reply", ann, at = 110, content = "hi back", tags = listOf(listOf("e", "post"), listOf("p", me))),
                event("mention", bob, at = 120, content = "cc nostr:npub", tags = listOf(listOf("p", me))),
                event("quote", cat, at = 130, content = "look", tags = listOf(listOf("q", "post"), listOf("p", me))),
            ),
        )
        assertEquals(
            listOf(VaultActivity.Kind.QUOTE, VaultActivity.Kind.MENTION, VaultActivity.Kind.REPLY),
            lines.map { it.kind },
        )
        assertEquals(listOf("quote", "mention", "reply"), lines.map { it.openId })
        assertEquals("hi back", lines.last().preview)
        assertTrue(lines.none { it.aboutYourPost })
    }

    @Test fun `own events, blocked and outside authors are left out`() {
        val lines = build(
            listOf(
                event("post", me, at = 100),
                event("self", me, at = 105, tags = listOf(listOf("p", me))),
                event("blocked", bob, at = 110, tags = listOf(listOf("p", me))),
                event("blockedLike", bob, kind = 7, at = 111, tags = listOf(listOf("e", "post"))),
                event("spam", cat, at = 120, tags = listOf(listOf("p", me))),
                // Outside your network only hides posts that tag you, as in Notes.
                event("like", cat, kind = 7, at = 130, tags = listOf(listOf("e", "post"))),
            ),
            isBlocked = { it == bob },
            isOutside = { it == cat },
        )
        assertEquals(listOf("reaction-post"), lines.map { it.id })
    }

    @Test fun `zaps fold per post and sum, while comments and profile zaps stand alone`() {
        val lines = build(
            listOf(
                event("post", me, at = 100, content = "zap me"),
                zapReceipt("z1", from = ann, on = "post", sats = 21, at = 110),
                zapReceipt("z2", from = bob, on = "post", sats = 1000, at = 120),
                zapReceipt("z3", from = cat, on = "post", sats = 5, at = 130, comment = "great post"),
                zapReceipt("z4", from = ann, on = null, sats = 100, at = 140),
                zapReceipt("mine", from = me, on = "post", sats = 9, at = 150),
            ),
        )
        assertEquals(listOf("z4", "z3", "zap-post"), lines.map { it.id })
        assertNull(lines[0].openId)
        assertEquals(100L, lines[0].sats)
        assertEquals("great post", lines[1].preview)
        assertEquals("post", lines[1].openId)
        assertEquals(listOf(bob, ann), lines[2].actors)
        assertEquals(1021L, lines[2].sats)
        assertEquals("zap me", lines[2].preview)
        // Only the folded line quotes your post; a comment is their words.
        assertEquals(listOf(false, false, true), lines.map { it.aboutYourPost })
    }

    @Test fun `reposts of your post fold`() {
        val lines = build(
            listOf(
                event("post", me, at = 100, content = "share this"),
                event("rp1", ann, kind = 6, at = 110, tags = listOf(listOf("e", "post"), listOf("p", me))),
                event("rp2", bob, kind = 6, at = 120, tags = listOf(listOf("e", "post"), listOf("p", me))),
            ),
        )
        assertEquals(1, lines.size)
        assertEquals(VaultActivity.Kind.REPOST, lines[0].kind)
        assertEquals(listOf(bob, ann), lines[0].actors)
    }

    @Test fun `articles and highlights that tag you`() {
        val lines = build(
            listOf(
                event("art", ann, kind = 30023, at = 110, content = "long body", tags = listOf(listOf("title", "My Essay"), listOf("p", me))),
                event("hl", bob, kind = 9802, at = 120, content = "a quoted line", tags = listOf(listOf("p", me))),
            ),
        )
        assertEquals(listOf(VaultActivity.Kind.HIGHLIGHT, VaultActivity.Kind.ARTICLE), lines.map { it.kind })
        assertEquals("My Essay", lines[1].preview)
    }

    @Test fun `follows on one day fold and interleave by time`() {
        val day1 = 1_790_000_000L
        val lines = build(
            listOf(event("mention", cat, at = day1 + 50, tags = listOf(listOf("p", me)))),
            follows = listOf(
                VaultActivity.Follow(ann, day1),
                VaultActivity.Follow(bob, day1 + 100),
                VaultActivity.Follow(cat, day1 + 3 * 86_400),
            ),
        )
        assertEquals(
            listOf(VaultActivity.Kind.FOLLOW, VaultActivity.Kind.FOLLOW, VaultActivity.Kind.MENTION),
            lines.map { it.kind },
        )
        assertEquals(listOf(cat), lines[0].actors)
        assertEquals(listOf(bob, ann), lines[1].actors)
        assertEquals(day1 + 100, lines[1].createdAt)
        assertNull(lines[1].openId)
    }

    @Test fun `no owner, no lines`() {
        val lines = VaultActivity.build(
            listOf(event("x", ann, at = 1, tags = listOf(listOf("p", "")))),
            owner = "",
            noteKinds = noteKinds,
        )
        assertTrue(lines.isEmpty())
    }

    @Test fun `who names one, two, or the first and a count`() {
        val name: (String) -> String = { it.take(1) }
        assertEquals("Someone", VaultActivity.who(emptyList(), name))
        assertEquals("b", VaultActivity.who(listOf(ann), name))
        assertEquals("b and c", VaultActivity.who(listOf(ann, bob), name))
        assertEquals("b and 3 others", VaultActivity.who(listOf(ann, bob, cat, me), name))
    }

    // Clock guard (Logen 11-02: the Vault froze on a future date). Mirrors iOS.

    @Test fun futureMeansMoreThanTenMinutesAhead() {
        val now = 1_800_000_000L
        assertTrue(!VaultActivity.isFuture(now - 86_400L * 90, now))
        assertTrue(!VaultActivity.isFuture(now + 600, now))
        assertTrue(VaultActivity.isFuture(now + 601, now))
    }

    @Test fun refreshSinceNeverAsksForTheFuture() {
        val now = 1_800_000_000L
        assertNull(VaultActivity.refreshSince(null, now))
        assertEquals(now - 3_660, VaultActivity.refreshSince(now - 3_600, now))
        // Never ahead of now (Logen 11-14): a note dated minutes ahead must not hide the ones made meanwhile.
        assertEquals(now - 60, VaultActivity.refreshSince(now + 31_536_000, now))
        assertEquals(now - 60, VaultActivity.refreshSince(now + 300, now))
    }

    @Test fun aFutureDatedLikeOnAnOldNoteMakesNoLine() {
        val now = 1_800_000_000L
        val old = event("n1", me, at = now - 86_400L * 90, content = "old note")
        val like = event("r1", ann, kind = 7, at = now + 31_536_000, tags = listOf(listOf("e", "n1")))
        val reply = event("x1", bob, at = now - 60, content = "hi", tags = listOf(listOf("p", me)))
        val lines = VaultActivity.build(listOf(old, like, reply), me, noteKinds, zone = ZoneOffset.UTC, now = now)
        assertEquals(listOf("x1"), lines.map { it.id })
    }

    /** ··· › Outside your web: exactly what the list leaves out, and nothing else (toolbar audit, 11-04). */
    @Test
    fun `outside only lists the posts from outside your web that tag you`() {
        val mine = event("n1", me, at = 100, content = "my note")
        val events = listOf(
            mine,
            event("r1", ann, at = 200, content = "in web reply", tags = listOf(listOf("e", "n1"), listOf("p", me))),
            event("r2", cat, at = 300, content = "outside reply", tags = listOf(listOf("e", "n1"), listOf("p", me))),
            event("m1", cat, at = 310, content = "outside mention", tags = listOf(listOf("p", me))),
            event("x1", cat, at = 320, content = "outside, not to me"),
            event("l1", cat, kind = 7, at = 330, content = "+", tags = listOf(listOf("e", "n1"), listOf("p", me))),
            event("s1", cat, kind = 6, at = 340, tags = listOf(listOf("e", "n1"), listOf("p", me))),
            event("b1", bob, at = 350, content = "blocked outsider", tags = listOf(listOf("p", me))),
        )
        val outside: (String) -> Boolean = { it == cat || it == bob }
        val follows = listOf(VaultActivity.Follow(cat, 360))
        val lines = VaultActivity.build(
            events, me, noteKinds, follows, isBlocked = { it == bob }, isOutside = outside,
            zone = ZoneOffset.UTC, outsideOnly = true,
        )
        assertEquals(listOf("m1", "r2"), lines.map { it.id })
        assertEquals(listOf(VaultActivity.Kind.MENTION, VaultActivity.Kind.REPLY), lines.map { it.kind })
        // The list itself still leaves them out.
        val list = VaultActivity.build(events, me, noteKinds, follows, isBlocked = { it == bob }, isOutside = outside, zone = ZoneOffset.UTC)
        assertTrue(list.none { it.id == "r2" || it.id == "m1" })
        assertTrue(list.any { it.id == "r1" })
    }
}
