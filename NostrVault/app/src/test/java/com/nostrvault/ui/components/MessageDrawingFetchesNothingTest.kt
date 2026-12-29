package com.nostrvault.ui.components

import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.MessageEmoji
import com.nostrvault.data.model.MessageLine
import com.nostrvault.data.model.MessageLinks
import com.nostrvault.data.model.groups.GroupLink
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.relay.HavenBridge
import com.nostrvault.service.CustomEmoji
import com.nostrvault.service.DMFile
import com.nostrvault.service.MessageCardSource
import com.nostrvault.service.MessageCards
import com.nostrvault.service.PayState
import com.nostrvault.service.music.LockedAudio
import com.nostrvault.service.music.MusicPlayer
import com.nostrvault.ui.navigation.CarriedEvent
import com.nostrvault.ui.screens.dm.DMAttachment
import com.nostrvault.ui.screens.dm.HeldMedia
import com.nostrvault.ui.screens.dm.dmPreviewText
import java.io.File
import java.io.IOException
import java.net.Proxy
import java.net.ProxySelector
import java.net.SocketAddress
import java.net.URI
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Drawing a message makes no network request, whatever it links: everything a bubble, a list row, a quoted reply
 * and a notification work out for it runs here with every relay, page and picture host watched.
 *
 * Left out: a relay group's chat already loads the names of the people a message mentions with nostr:npub or
 * nprofile (GroupChatMedia.profilesFor). That lookup is unchanged and is not part of the drawing.
 */
class MessageDrawingFetchesNothingTest {
    private val id = "cd".repeat(32)
    private val author = "a1".repeat(32)
    private val npub = HavenBridge.encodeNpub(author)!!
    private fun locked(mime: String) = DMFile.fileLink("https://files.example/x", "1".repeat(64), "2".repeat(24), null, mime)

    private val links = listOf(
        "nostr:" + HavenBridge.hexToNote1(id)!!,
        HavenBridge.encodeNevent(id, author, 1)!!,
        "nostr:" + HavenBridge.encodeNaddr("a", author, 30023)!! + ".",
        HavenBridge.encodeNaddr("b", author, 30311)!!,
        HavenBridge.encodeNaddr("c", author, 36787)!!,
        HavenBridge.encodeNaddr("d", author, 30000)!!,
        HavenBridge.encodeNaddr("e", author, 30402)!!,
        "nostr:" + GroupLink.naddr(GroupRef("wss://groups.example", "abc")),
        "nostrvault://group?ref=groups.example%27abc",
        "https://nostrvault.app/g/groups.example'abc",
        "https://nostrvault.app/thread/" + HavenBridge.encodeNevent("ef".repeat(32), author, 1)!!,
        "https://nostrvault.app/p/$npub",
        npub, "nostr:" + HavenBridge.encodeNprofile(author, listOf("wss://picked.example"))!!,
        "https://youtu.be/dQw4w9WgXcQ", "https://example.com/page", "https://njump.me/$npub",
        "https://pictures.example/a.jpg,", "https://pictures.example/a.gif", "https://pictures.example/a.mp4",
        locked("image/png"), locked("video/mp4"), locked("audio/mpeg"), locked("application/pdf"),
        HavenBridge.encodeNaddr("f", author, 30054)!!,
        "lightning:$INVOICE", INVOICE, "cashu:cashuB" + "o2F0gaJhaUgA_9SL".repeat(4),
        "https://sounds.example/a.mp3", "https://sounds.example/a.flac?x=1", "https://wavlake.com/track/x", ":cat:",
    )
    private val emojiTags = listOf(listOf("emoji", "cat", "https://pictures.example/cat.png"))

    private companion object {
        const val INVOICE = "lnbc21u1p50l9cqpp5qqqsyqcyq5rqwzqfpg9scrgwpugpzysnzs23v9ccrydpk8qarc0sdq6gdhkven9v5sxvmmjypxx7em9dcxqrrssqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqsz8ap9"
    }

    private object NoNetwork : ProxySelector() {
        val asked = mutableListOf<URI>()
        override fun select(uri: URI): List<Proxy> { asked += uri; return listOf(Proxy.NO_PROXY) }
        override fun connectFailed(uri: URI, sa: SocketAddress, e: IOException) = Unit
    }

    private class Watched : MessageCardSource {
        val asked = mutableListOf<String>()
        override fun account() = "me"
        override fun held(key: String): FeedNote? = null
        override fun isDeleted(id: String) = false
        override fun deviceRelays() = listOf("ws://127.0.0.1:3355")
        override fun ownRelays() = listOf("wss://mine.example").also { asked += it }
        override fun isOnDevice(url: String) = "127.0.0.1" in url
        override fun isVault(url: String) = false
        override suspend fun authorRelays(author: String, askVaults: Boolean) = listOf("wss://theirs.example").also { asked += it }
        override suspend fun ask(filter: JsonObject, relays: List<String>, onAnswered: () -> Unit): List<CarriedEvent> {
            asked += relays
            return emptyList()
        }
    }

    @Test fun everyLinkTypeDrawsWithoutARequest() = runTest {
        val before = ProxySelector.getDefault()
        ProxySelector.setDefault(NoNetwork)
        val source = Watched()
        val cards = MessageCards(source, this)
        try {
            for (message in links + links.joinToString("\n")) {
                val parts = DMAttachment.split(message, withVideos = true)
                // A request's pictures and videos all wait.
                val media = parts.images + parts.videos
                assertEquals(emptyList<String>(), HeldMedia(media, holding = true, tapped = emptySet()) {}.shown)
                val parsed = MessageLinks.parse(parts.text)
                MessageMentions.pieces(parsed.words, emptyMap())
                for (card in parsed.cards) { cards.state(card); cards.lookOnDevice(card); MessageCardText.plays(card, null) }
                for (item in parsed.items) when (item) {
                    is MessageLinks.Token.Invoice -> messageInvoice(item.match, PayState.Idle, 0, hasWallet = true, canPay = true, copied = false)
                    is MessageLinks.Token.Audio -> { MessageAudio.host(item.url); MessageAudio.lockedDetail(item.url, null); LockedAudio.id(item.url) }
                    else -> Unit
                }
                // No picture is here, so every emoji is its name.
                val emoji = MessageEmoji.of(message, emojiTags)
                assertTrue(MessageEmoji.runs(message, emoji, here = emptySet()).none { it is CustomEmoji.Segment.Emoji })
                assertTrue(message, MessageLine.of(message).isNotEmpty())
                assertTrue(message, dmPreviewText(message).isNotEmpty())
            }
        } finally {
            ProxySelector.setDefault(before)
        }
        assertEquals("only the relay inside the app is read", setOf("ws://127.0.0.1:3355"), source.asked.toSet())
        assertEquals(emptyList<URI>(), NoNetwork.asked)
        assertEquals("nothing plays", null, MusicPlayer.current.value)
    }

    /** Each new kind of link is in the list above as what it is drawn as. */
    @Test fun theListHoldsEveryKindOfItem() {
        val items = MessageLinks.tokens(links.joinToString("\n"))
        for (kind in listOf(MessageLinks.Token.Post::class, MessageLinks.Token.Invoice::class, MessageLinks.Token.Audio::class, MessageLinks.Token.Cashu::class)) {
            assertTrue(kind.simpleName, items.any { kind.isInstance(it) })
        }
    }

    /** The drawing code has nothing to fetch with: no image loader call, no profile lookup, no relay query. */
    @Test fun theDrawingCodeHasNothingToFetchWith() {
        val fetches = Regex("""AsyncImage|ImageRequest|\.enqueue\(|fetchMissing|fetchProfile|queryRawEvents|AvatarImage|LiveStreamEmbed\(|QuotedNoteCard\(|CustomEmojiImage\(|Artwork\(|AudioFileCard\(|URL\(|OkHttp|DMFileLoader""")
        for (file in listOf("ui/components/MessageCard.kt", "ui/components/MessageMentionText.kt", "ui/screens/dm/DMHeldMediaBox.kt", "data/model/MessageLinks.kt", "data/model/MessageLine.kt",
            "ui/components/MessageInvoiceCard.kt", "ui/components/LightningInvoiceCard.kt", "ui/components/MessageCashuChip.kt",
            "ui/components/MessageAudioRow.kt", "ui/components/MessagePictures.kt", "data/model/MessageEmoji.kt")) {
            val code = File("src/main/java/com/nostrvault/$file").readText()
            assertEquals(file, emptyList<String>(), fetches.findAll(code).map { it.value }.toList())
        }
    }

    /** An audio row starts nothing by being drawn: its player calls are all behind the tap. */
    @Test fun anAudioRowOnlyActsOnATap() {
        val code = File("src/main/java/com/nostrvault/ui/components/MessageAudioRow.kt").readText()
        assertEquals(null, Regex("""LaunchedEffect|SideEffect|DisposableEffect|produceState""").find(code)?.value)
        val calls = Regex("""(?m)^.*(?:playTracks|togglePlayPause|\.tap)\(.*$""").findAll(code).map { it.value.trim() }.toList()
        assertEquals(3, calls.size)
        for (call in calls) assertTrue(call, call.startsWith("onTap = {") || code.substringBefore(call).trimEnd().let { it.endsWith("onTap = {") || it.endsWith("togglePlayPause()") })
    }

    @Test fun aTappedPictureIsTheOnlyOneTheViewerGets() {
        val media = listOf("https://p.example/1.jpg", "https://p.example/2.jpg", "https://p.example/3.mp4")
        val held = HeldMedia(media, holding = true, tapped = setOf(1)) {}
        assertEquals(listOf(media[1]), held.shown)
        assertTrue(held.waits(media[0]) && !held.waits(media[1]) && held.waits(media[2]))
        assertEquals(media, HeldMedia(media, holding = false, tapped = emptySet()) {}.shown)
    }
}
