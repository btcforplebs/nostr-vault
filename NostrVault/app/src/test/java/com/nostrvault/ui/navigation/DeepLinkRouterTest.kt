package com.nostrvault.ui.navigation

import com.nostrvault.data.model.VaultViewMode
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * The router is the one place that maps outside taps to screens, so these
 * pin the mapping itself — including the cases where the honest answer is
 * "no destination", which is what keeps a bad link from dumping the user
 * somewhere arbitrary.
 */
class DeepLinkRouterTest {

    private val hexNote = "a".repeat(64)
    private val hexAuthor = "b".repeat(64)

    /** Decodes exactly one entity of each kind, so a test that passes proves the
     *  router asked the decoder rather than passing bech32 through as hex. */
    private val decoder = object : NostrEntityDecoder {
        override fun noteToHex(note1: String) = if (note1 == "note1good") hexNote else null
        override fun neventToHex(nevent1: String) = if (nevent1 == "nevent1good") hexNote else null
        override fun npubToHex(npub: String) = if (npub == "npub1good") hexAuthor else null
        override fun nprofileToHex(nprofile: String) = if (nprofile == "nprofile1good") hexAuthor else null
        override fun naddrToCoordinate(naddr1: String) = when (naddr1) {
            "naddr1qqart" -> com.nostrvault.data.model.QuoteRef.Coordinate(30023, hexAuthor, "a/b?c#d")
            "naddr1qqdm" -> com.nostrvault.data.model.QuoteRef.Coordinate(4, hexAuthor, "")
            "naddr1qqpf" -> com.nostrvault.data.model.QuoteRef.Coordinate(0, hexAuthor, "")
            else -> null
        }
    }

    private fun route(uri: String) = DeepLinkRouter.fromUri(uri, decoder)?.route

    @Test fun `app link destinations map to screens`() {
        assertEquals(Screen.Feed.route, route("nostrvault://feed"))
        assertEquals(Screen.DMInbox.route, route("nostrvault://dms"))
        // Search is the WoT page's now; old links land there.
        assertEquals(Screen.WOT.route, route("nostrvault://search"))
        assertEquals(Screen.Dashboard.route, route("nostrvault://relay"))
        // Media and Relay are one Vault tab; the link picks its half.
        assertEquals(Screen.Dashboard.route, route("nostrvault://media"))
        assertEquals(true, DeepLinkRouter.fromUri("nostrvault://media", decoder)!!.vaultMedia)
        assertEquals(false, DeepLinkRouter.fromUri("nostrvault://relay", decoder)!!.vaultMedia)
        assertEquals(Screen.Wallet.route, route("nostrvault://wallet"))
        assertEquals(Screen.ComposeNote.createRoute(), route("nostrvault://compose"))
    }

    @Test fun `mediapaste opens the Vault tab's Media half with a paste request`() {
        val target = DeepLinkRouter.fromUri("nostrvault://mediapaste", decoder)!!
        assertEquals(Screen.Dashboard.route, target.route)
        assertEquals(true, target.vaultMedia)
        assertEquals(true, target.mediaPaste)
        assertEquals(false, DeepLinkRouter.fromUri("nostrvault://media", decoder)!!.mediaPaste)
    }

    @Test fun `clipboard paste prefers media, then a link`() {
        assertEquals(ClipboardMedia.ContentUri("content://x/1"), ClipboardMedia.from("content://x/1", "https://a.example/b.jpg"))
        assertEquals(ClipboardMedia.Link("https://a.example/b.jpg"), ClipboardMedia.from(null, "  https://a.example/b.jpg \n"))
        assertEquals(ClipboardMedia.NotALink, ClipboardMedia.from(null, "hello there"))
        assertEquals(ClipboardMedia.NotALink, ClipboardMedia.from(null, "ftp://a.example/b"))
        assertEquals(ClipboardMedia.Empty, ClipboardMedia.from(null, "  "))
        assertEquals(ClipboardMedia.Empty, ClipboardMedia.from(null, null))
    }

    @Test fun `bare scheme and trailing slash open the feed`() {
        assertEquals(Screen.Feed.route, route("nostrvault://"))
        assertEquals(Screen.Feed.route, route("nostrvault://feed/"))
    }

    @Test fun `unknown destination yields nothing rather than a guess`() {
        assertNull(route("nostrvault://sparkles"))
        assertNull(route("https://example.com/note1good"))
    }

    @Test fun `nostr entities open the note or the profile`() {
        assertEquals(Screen.NoteDetail.createRoute(hexNote), route("nostr:note1good"))
        assertEquals(Screen.NoteDetail.createRoute(hexNote), route("nostr:nevent1good"))
        assertEquals(Screen.Profile.createRoute(hexAuthor), route("nostr:npub1good"))
        assertEquals(Screen.Profile.createRoute(hexAuthor), route("nostr:nprofile1good"))
        // Bare, as another app might share it
        assertEquals(Screen.NoteDetail.createRoute(hexNote), route("note1good"))
    }

    @Test fun `an entity the decoder rejects is not routed`() {
        assertNull(route("nostr:note1typo"))
        assertNull(route("nostr:npub1typo"))
    }

    @Test fun `an naddr link opens the address screen with only the bech32 in the route`() {
        assertEquals(Screen.AddressLink.createRoute("naddr1qqart"), route("nostr:naddr1qqart"))
        assertEquals("naddr/naddr1qqart", route("nostr:naddr1qqart"))
        // Shared text, upper case, and the nostr: prefix all take the same validated path.
        assertEquals("naddr/naddr1qqart", route("naddr1qqart"))
        assertEquals("naddr/naddr1qqart", route("NOSTR:NADDR1QQART"))
    }

    @Test fun `an naddr that does not decode, or names a non-addressable kind, opens nothing`() {
        assertNull(route("nostr:naddr1qqxnzd3exyc"))
        assertNull(route("nostr:naddr1qqdm"))
        assertNull(route("nostr:naddr1qqpf"))
    }

    @Test fun `an naddr with characters outside bech32 never reaches the decoder or a route`() {
        assertNull(route("nostr:naddr1qqart/../settings"))
        assertNull(route("nostr:naddr1qqart#x"))
        assertNull(route("nostr:naddr1qqart%2F"))
        assertNull(route("nostr:naddr1"))
    }

    @Test fun `even a decoder that accepts anything cannot put route characters in the route`() {
        val lenient = object : NostrEntityDecoder by decoder {
            override fun naddrToCoordinate(naddr1: String) =
                com.nostrvault.data.model.QuoteRef.Coordinate(30023, hexAuthor, "")
        }
        listOf("naddr1qqart/../settings", "naddr1qqart#x", "naddr1qqart%2F", "naddr1qqb").forEach {
            assertNull(it, DeepLinkRouter.fromUri("nostr:$it", lenient))
        }
        assertEquals("naddr/naddr1qqart", DeepLinkRouter.fromUri("nostr:naddr1qqart", lenient)?.route)
        // A query is dropped before the entity is read, as for every nostr: link.
        assertEquals("naddr/naddr1qqart", DeepLinkRouter.fromUri("nostr:naddr1qqart?x=/../settings", lenient)?.route)
    }

    @Test fun `hex ids are accepted directly`() {
        assertEquals(Screen.NoteDetail.createRoute(hexNote), route("nostrvault://note/$hexNote"))
        assertEquals(Screen.Profile.createRoute(hexAuthor), route("nostrvault://profile/$hexAuthor"))
        // 63 characters is not an event id.
        assertNull(route("nostrvault://note/" + "a".repeat(63)))
    }

    private val hexPost = "c".repeat(64)

    private fun eventJson(id: String, kind: Int, tags: String = "[]", content: String = "gm") =
        """{"id":"$id","pubkey":"$hexAuthor","created_at":1800000000,"kind":$kind,"tags":$tags,"content":"$content","sig":"00"}"""

    @Test fun `a mention notification lands on its Vault line, its copy cached`() {
        val target = DeepLinkRouter.fromNotification(
            "mention", hexNote, hexAuthor, "npub1abc", event = eventJson(hexNote, 1, content = "hello"),
        )
        // Logen 2026-12-07 (iOS #3215): the Vault tab, on the line, not the post over the Feed.
        assertEquals(Screen.Dashboard.route, target?.route)
        assertEquals(RelayFocusRequest("mention", hexNote, author = hexAuthor), target?.relayFocus)
        assertEquals("hello", target?.seedNote?.content)
        assertEquals("npub1abc", target?.accountNpub)
        assertNull(target?.overTab)
    }

    @Test fun `a mention without a carried copy still lands on its line, by id`() {
        for (type in listOf("mention", "reply", "quote")) {
            val target = DeepLinkRouter.fromNotification(type, hexNote, hexAuthor, null)
            assertEquals(type, Screen.Dashboard.route, target?.route)
            assertEquals(type, RelayFocusRequest(type, hexNote), target?.relayFocus)
            assertNull(type, target?.seedNote)
        }
    }

    @Test fun `a like or zap carries the post it is about, for its folded line`() {
        val like = eventJson(hexNote, 7, tags = """[["e","$hexPost"],["p","$hexAuthor"]]""", content = "+")
        val post = eventJson(hexPost, 1, content = "my post")
        for (type in listOf("reaction", "zap", "repost")) {
            val carried = DeepLinkRouter.fromNotification(type, hexNote, hexAuthor, null, event = like, target = post)
            assertEquals(type, Screen.Dashboard.route, carried?.route)
            assertEquals(type, RelayFocusRequest(type, hexNote, targetId = hexPost, author = hexAuthor), carried?.relayFocus)
            assertEquals(type, "my post", carried?.seedNote?.content)
            // The post was not in the notification: its id from the like's e tag.
            val byId = DeepLinkRouter.fromNotification(type, hexNote, hexAuthor, null, event = like)
            assertEquals(type, RelayFocusRequest(type, hexNote, targetId = hexPost, author = hexAuthor), byId?.relayFocus)
            assertNull(type, byId?.seedNote)
        }
    }

    @Test fun `with no post named, a like or zap still lands in the Vault tab`() {
        // A zap on a profile has no e tag; an alert with no copy only names the like.
        val profileZap = eventJson(hexNote, 9735, tags = """[["p","$hexAuthor"]]""")
        val zap = DeepLinkRouter.fromNotification("zap", hexNote, hexAuthor, null, event = profileZap)
        assertEquals(Screen.Dashboard.route, zap?.route)
        assertEquals(RelayFocusRequest("zap", hexNote, author = hexAuthor), zap?.relayFocus)
        val like = DeepLinkRouter.fromNotification("reaction", hexNote, hexAuthor, null)
        assertEquals(RelayFocusRequest("reaction", hexNote), like?.relayFocus)
    }

    @Test fun `a carried copy that is not a whole event is ignored`() {
        val target = DeepLinkRouter.fromNotification("mention", hexNote, hexAuthor, null, event = """{"id":"$hexNote"}""")
        assertEquals(RelayFocusRequest("mention", hexNote), target?.relayFocus)
        assertNull(target?.seedNote)
        assertNull(NotificationNote.decode("not json"))
        assertNull(NotificationNote.decode(eventJson("abc", 1)))
    }

    @Test fun `a DM notification opens the conversation, not the gift wrap`() {
        val target = DeepLinkRouter.fromNotification("dm", hexNote, hexAuthor, null)
        assertEquals(Screen.DMThread.createRoute(hexAuthor), target?.route)
        assertNull(target?.accountNpub)
        assertNull(target?.relayFocus)
    }

    @Test fun `a gift wrap notification opens the inbox, not a thread with the wrap key`() {
        // The marker's author is the one-time wrapping key, not the sender.
        val target = DeepLinkRouter.fromNotification("giftwrap", hexNote, hexAuthor, null, peerOf = { null })
        assertEquals(Screen.DMInbox.route, target?.route)
    }

    @Test fun `a gift wrap the inbox has opened opens its conversation, as on iOS`() {
        val peer = "c".repeat(64)
        val target = DeepLinkRouter.fromNotification(
            "giftwrap", hexNote, hexAuthor, "npub1abc",
            peerOf = { if (it == hexNote) peer else null },
        )
        assertEquals(Screen.DMThread.createRoute(peer), target?.route)
        assertEquals("npub1abc", target?.accountNpub)
    }

    @Test fun `a new follower notification opens the follower's profile`() {
        val target = DeepLinkRouter.fromNotification("follow", hexNote, hexAuthor, "npub1abc")
        assertEquals(Screen.Profile.createRoute(hexAuthor), target?.route)
        assertEquals("npub1abc", target?.accountNpub)
        assertNull(target?.relayFocus)
        // iOS opens it over the Vault tab's Followers list.
        assertEquals(Screen.Dashboard.route, target?.overTab)
        assertEquals(NotificationTarget.FOLLOWERS, target?.behindFocus?.type)
    }

    @Test fun `a nostr link to a note opens on the current tab`() {
        assertNull(DeepLinkRouter.fromUri("nostrvault://note/$hexNote", decoder)?.overTab)
    }

    @Test fun `the folded new-followers alert opens the Followers list`() {
        val target = DeepLinkRouter.fromNotification("followers", "followers-npub1abc", "", "npub1abc")
        assertEquals(Screen.Dashboard.route, target?.route)
        assertEquals("npub1abc", target?.accountNpub)
        assertEquals(RelayFocusRequest(type = "followers", eventId = ""), target?.relayFocus)
        assertEquals(VaultViewMode.FOLLOWERS, NotificationTarget.viewFor("followers", zapsOnly = false))
    }

    @Test fun `the catch-up summary carries no event id and opens the feed`() {
        assertEquals(Screen.Feed.route, DeepLinkRouter.fromNotification("summary", "", "", "")?.route)
    }

    @Test fun `a notification missing its ids routes nowhere`() {
        assertNull(DeepLinkRouter.fromNotification("mention", null, hexAuthor, null))
        assertNull(DeepLinkRouter.fromNotification("dm", hexNote, "", null))
        assertNull(DeepLinkRouter.fromNotification(null, hexNote, hexAuthor, null))
    }

    @Test fun `group link opens the group's preview, with the link filled in`() {
        assertEquals("group_preview?ref=groups.example.com%27room%201", route("nostrvault://group?ref=groups.example.com%27room%201"))
        // No group: Join a group, empty.
        assertEquals("group_join", route("nostrvault://group"))
        assertEquals("group_join", route("nostrvault://group?ref="))
    }

    @Test fun `invite link fills in the code too, but never a code alone`() {
        val ref = com.nostrvault.data.model.groups.GroupRef("wss://gang.nostrvault.app", "abc123def456")
        val key = "a".repeat(64)
        val naddr = com.nostrvault.data.model.groups.GroupLink.naddr(ref, key)
        // The relay's key known: an naddr. Not known: host'id (nostr-tools refuses an naddr without author).
        assertEquals("group_preview?ref=$naddr&code=k7m2p9x4qa", route(com.nostrvault.data.model.groups.GroupLink.appLink(ref, key, "k7m2p9x4qa")))
        assertEquals("group_preview?ref=gang.nostrvault.app%27abc123def456&code=k7m2p9x4qa",
            route(com.nostrvault.data.model.groups.GroupLink.appLink(ref, code = "k7m2p9x4qa")))
        // The older host'id invite still opens.
        assertEquals("group_preview?ref=gang.nostrvault.app%27abc123def456&code=k7m2p9x4qa",
            route("nostrvault://group?ref=gang.nostrvault.app%27abc123def456&code=k7m2p9x4qa"))
        assertEquals("group_join", route("nostrvault://group?code=k7m2p9x4qa"))
    }

    @Test fun `a nostrvault app g link opens the preview with its code`() {
        val ref = com.nostrvault.data.model.groups.GroupRef("wss://gang.nostrvault.app", "abc123def456")
        val naddr = com.nostrvault.data.model.groups.GroupLink.naddr(ref)
        assertEquals("group_preview?ref=$naddr", route("https://nostrvault.app/g/$naddr"))
        assertEquals("group_preview?ref=$naddr&code=k7m2", route("https://www.nostrvault.app/g/$naddr?code=k7m2"))
        // host'id, encoded or not.
        assertEquals("group_preview?ref=gang.nostrvault.app%27abc123def456", route("https://nostrvault.app/g/gang.nostrvault.app%27abc123def456"))
        assertEquals("group_preview?ref=gang.nostrvault.app%27abc123def456&code=k7", route("https://nostrvault.app/g/gang.nostrvault.app'abc123def456?code=k7"))
        // Another host, or not an naddr, is not ours.
        assertNull(route("https://evil.example/g/$naddr"))
        assertNull(route("https://nostrvault.app/g/npub1xyz"))
        // /p/ still opens the profile.
        assertEquals(Screen.Profile.createRoute(hexAuthor), route("https://nostrvault.app/p/npub1good"))
    }

    @Test fun `nostr naddr of a group's 39000 opens its preview, not a note`() {
        val groupDecoder = object : NostrEntityDecoder by decoder {
            override fun naddrToCoordinate(naddr1: String) = com.nostrvault.data.model.QuoteRef.Coordinate(39000, hexAuthor, "abc")
        }
        assertEquals("group_preview?ref=naddr1qqgrp", DeepLinkRouter.fromUri("nostr:naddr1qqgrp", groupDecoder)?.route)
    }
}
