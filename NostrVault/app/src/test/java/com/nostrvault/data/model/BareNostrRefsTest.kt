package com.nostrvault.data.model

import com.nostrvault.relay.HavenBridge
import com.nostrvault.ui.components.ContentSegment
import com.nostrvault.ui.components.parseContentSegments
import com.nostrvault.ui.components.NostrMentions
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Written without `nostr:`, a person still reads as a mention and a post is a
 * short link that fetches nothing (Logen 2026-12-30); pasting any of them
 * into search opens what they name (iOS BareReferenceTests, #1250).
 */
class BareNostrRefsTest {
    private val id = "a".repeat(64)
    private val pubkey = "b".repeat(64)

    private val note = bech32("note", ByteArray(32) { 0xAA.toByte() })
    private val nevent = HavenBridge.encodeNevent(id, pubkey, 1)!!
    private val npub = HavenBridge.encodeNpub(pubkey)!!
    private val nprofile = HavenBridge.encodeNprofile(pubkey, listOf("wss://r.example"))!!
    private val naddr = HavenBridge.encodeNaddr("my-article", pubkey, 30023)!!

    // ── Content split ──

    @Test fun `only bare people get the prefix when reading`() {
        assertEquals("by nostr:$nprofile.", BareNostrRefs.prefixBarePeople("by $nprofile."))
        for (code in listOf(nevent, naddr, note)) assertEquals("look $code here", BareNostrRefs.prefixBarePeople("look $code here"))
        assertEquals("look nostr:$nevent here $npub", BareNostrRefs.prefixBarePosts("look $nevent here $npub"))
    }

    @Test fun `a plain post is a short link where it stands, and nothing is fetched for it`() {
        for (code in listOf(nevent, note, naddr)) {
            val event = FeedNote.fromEvent("1".repeat(64), pubkey, "see $code, ok", emptyList(), 1_700_000_000L, 1, null)
            // The lookup, the frame and the author fetch all go by this list.
            assertEquals(emptyList<String>(), event.quotedEventIds)
            val label = code.take(code.indexOf('1') + 3) + "…" + code.takeLast(4)
            assertEquals(
                listOf(ContentSegment.PlainText("see "), ContentSegment.Url("nostr:$code", label), ContentSegment.PlainText(", ok")),
                parseContentSegments(event.content, emptySet()),
            )
            assertTrue(BareNostrRefs.opensInApp("nostr:$code"))
            val framed = FeedNote.fromEvent("1".repeat(64), pubkey, "see NOSTR:$code", emptyList(), 1_700_000_000L, 1, null)
            assertEquals(1, framed.quotedEventIds.size)
        }
        assertEquals("nevent1qq", BareNostrRefs.label(nevent).substringBefore("…"))
        assertFalse(BareNostrRefs.opensInApp("nostr:$npub"))
    }

    @Test fun `the same post plain and with the prefix is a link and a frame`() {
        val event = FeedNote.fromEvent("1".repeat(64), pubkey, "$nevent nostr:$note", emptyList(), 1_700_000_000L, 1, null)
        assertEquals(listOf(id), event.quotedEventIds)
    }

    @Test fun `a note saved with a plain quote loses its frame when read back`() {
        val plain = FeedNote.fromEvent("1".repeat(64), pubkey, "see $nevent", emptyList(), 1_700_000_000L, 1, null)
        val framed = FeedNote.fromEvent("2".repeat(64), pubkey, "nostr:$note and $nevent", emptyList(), 1_700_000_000L, 1, null)
        val saved = listOf(plain.copy(quotedEventIds = listOf(id)), framed)
        val json = kotlinx.serialization.json.Json
        val text = json.encodeToString(SavedFeedNotes, saved)
        assertEquals(listOf(emptyList(), listOf(id)), json.decodeFromString(SavedFeedNotes, text).map { it.quotedEventIds })
    }

    @Test fun `a condensed line, copied text and a notification`() {
        val text = "see $nevent by $npub"
        val (line, links) = NostrMentions.toPlainTextWithMentions(text, emptyMap())
        val label = BareNostrRefs.label(nevent)
        assertEquals("see $label by @${pubkey.take(8)}…", line)
        assertEquals(listOf(label to "nostr:$nevent", "@${pubkey.take(8)}…" to pubkey), links)
        assertEquals("see $nevent", NostrMentions.toPlainText("see $nevent", emptyMap(), plainPost = { it.code }))
        assertEquals("see now", NostrMentions.toPlainText("see $nevent now", emptyMap(), plainPost = { "" }))
    }

    @Test fun `an article's plain post is a markdown link and code is left alone`() {
        val link = "[${BareNostrRefs.label(nevent)}](nostr:$nevent)"
        assertEquals("Read $link.", BareNostrRefs.markdownLinks("Read $nevent."))
        assertEquals("[the recap](nostr:$nevent)", BareNostrRefs.markdownLinks("[the recap]($nevent)"))
        for (kept in listOf("`$nevent`", "```\n$nevent\n```", "[$nevent](https://a.example)", "nostr:$nevent", "https://njump.me/$nevent")) {
            assertEquals(kept, BareNostrRefs.markdownLinks(kept))
        }
        assertEquals("```\n$nevent\n```\n$link", BareNostrRefs.markdownLinks("```\n$nevent\n```\n$nevent"))
    }

    @Test fun `at before a bare profile is dropped`() {
        assertEquals("hi nostr:$npub!", BareNostrRefs.prefixBarePeople("hi @$npub!"))
    }

    @Test fun `prefixed references are left alone`() {
        val text = "nostr:$nevent and nostr:$nprofile"
        assertEquals(text, BareNostrRefs.prefixBarePeople(text))
    }

    @Test fun `reference inside a URL stays in the URL`() {
        val text = "https://njump.me/$nevent and https://x.com/?p=$npub"
        assertEquals(text, BareNostrRefs.prefixBarePeople(text))
    }

    @Test fun `words that only look like references stay text`() {
        assertEquals("note1st thing, npub1abc", BareNostrRefs.prefixBarePeople("note1st thing, npub1abc"))
        val broken = nevent.dropLast(1) + (if (nevent.last() == 'q') "p" else "q")
        assertEquals(broken, BareNostrRefs.prefixBarePeople(broken))
    }

    @Test fun `nsec is never touched`() {
        val nsec = HavenBridge.encodeNsec(id)!!
        assertEquals("oops $nsec", BareNostrRefs.prefixBarePeople("oops $nsec"))
        assertNull(BareNostrRefs.target(nsec))
    }

    @Test fun `only prefixed quotes are read, both are found in a post being written`() {
        val text = "a $nevent b nostr:$note c $naddr"
        assertEquals(listOf(note), QuoteRef.identifiers(text))
        assertEquals(listOf(nevent, note, naddr), QuoteRef.writtenIdentifiers(text))
    }

    @Test fun `bare profile renders as a mention and a framed quote leaves the text`() {
        val segments = parseContentSegments("Credit to $nprofile for this:\nnostr:$nevent", emptySet())
        val mention = segments.filterIsInstance<ContentSegment.Mention>().single()
        assertEquals(pubkey, mention.pubkey)
        val text = segments.filterIsInstance<ContentSegment.PlainText>().joinToString("") { it.text }
        assertTrue(text, "nevent1" !in text && "nprofile1" !in text)
    }

    // ── Search parse ──

    @Test fun `pasted references open what they name`() {
        val coordinate = QuoteRef.Coordinate(30023, pubkey, "my-article")
        val cases = listOf(
            note to BareNostrRefs.Target.Note(id),
            nevent to BareNostrRefs.Target.Note(id),
            "nostr:$nevent" to BareNostrRefs.Target.Note(id),
            "  $nevent\n" to BareNostrRefs.Target.Note(id),
            naddr to BareNostrRefs.Target.Address(naddr, coordinate),
            "nostr:$naddr" to BareNostrRefs.Target.Address(naddr, coordinate),
            npub to BareNostrRefs.Target.Profile(pubkey),
            "@$npub" to BareNostrRefs.Target.Profile(pubkey),
            nprofile to BareNostrRefs.Target.Profile(pubkey),
            "nostr:$nprofile" to BareNostrRefs.Target.Profile(pubkey),
            nprofile.uppercase() to BareNostrRefs.Target.Profile(pubkey),
        )
        for ((pasted, expected) in cases) assertEquals(pasted, expected, BareNostrRefs.pastedTarget(pasted))
    }

    @Test fun `ordinary searches are not references`() {
        for (query in listOf("jack", "notebook", "note1st", "#bitcoin", "https://example.com", "nevent1zzzz", "")) {
            assertNull(query, BareNostrRefs.pastedTarget(query))
        }
    }

    /** BIP-173 bech32, for a `note1` (HavenBridge only decodes those). */
    private fun bech32(hrp: String, data: ByteArray): String {
        val charset = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"
        val words = mutableListOf<Int>()
        var acc = 0; var bits = 0
        for (b in data) {
            acc = (acc shl 8) or (b.toInt() and 0xff); bits += 8
            while (bits >= 5) { bits -= 5; words.add((acc shr bits) and 31) }
        }
        if (bits > 0) words.add((acc shl (5 - bits)) and 31)
        fun polymod(values: List<Int>): Int {
            val gen = intArrayOf(0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3)
            var chk = 1
            for (v in values) {
                val top = chk ushr 25
                chk = ((chk and 0x1ffffff) shl 5) xor v
                for (i in 0 until 5) if ((top ushr i) and 1 == 1) chk = chk xor gen[i]
            }
            return chk
        }
        val expanded = hrp.map { it.code ushr 5 } + 0 + hrp.map { it.code and 31 }
        val mod = polymod(expanded + words + List(6) { 0 }) xor 1
        val checksum = List(6) { (mod ushr (5 * (5 - it))) and 31 }
        return hrp + "1" + (words + checksum).joinToString("") { charset[it].toString() }
    }
}
