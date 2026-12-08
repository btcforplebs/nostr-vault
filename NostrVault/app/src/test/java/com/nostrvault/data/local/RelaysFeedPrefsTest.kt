package com.nostrvault.data.local

import com.nostrvault.data.local.RelaysFeedRelays.Entry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** The Relays feed's relay rules (plan §2b, §2c). */
class RelaysFeedPrefsTest {
    @Test fun aTypedAddressIsNormalised() {
        assertEquals("wss://relay.primal.net", RelaysFeedRelays.normalize("  relay.primal.net/ "))
        assertEquals("wss://relay.primal.net", RelaysFeedRelays.normalize("WSS://Relay.Primal.NET/#top"))
        assertEquals("wss://nostr.example:4443/inbox", RelaysFeedRelays.normalize("wss://nostr.example:4443/inbox/"))
        assertEquals("ws://127.0.0.1:7781", RelaysFeedRelays.normalize("ws://127.0.0.1:7781"))
    }

    @Test fun anythingElseIsRefused() {
        for (bad in listOf("", "   ", "ws://relay.example", "https://relay.example", "wss://", "wss://a b",
            "wss://abc.onion", "wss://box.fips", "wss://user@relay.example", "ws://192.168.1.4:7777")) {
            assertNull(bad, RelaysFeedRelays.normalize(bad))
        }
    }

    @Test fun tickingStopsAtTen() {
        val ten = (1..10).map { "wss://r$it.example" }
        assertNull(RelaysFeedRelays.toggle(ten, "wss://r11.example"))
        assertEquals(ten - "wss://r3.example", RelaysFeedRelays.toggle(ten, "wss://r3.example"))
        assertEquals(listOf("wss://a.example"), RelaysFeedRelays.toggle(emptyList(), "wss://a.example"))
    }

    @Test fun aPasteIsKeptAndTickedWhenThereIsRoom() {
        val added = RelaysFeedRelays.add(Entry(), "relay.example")!!
        assertEquals(Entry(listOf("wss://relay.example"), listOf("wss://relay.example")), added)
        assertNull(RelaysFeedRelays.add(Entry(), "http://nope"))
        val full = Entry((1..10).map { "wss://r$it.example" })
        val kept = RelaysFeedRelays.add(full, "wss://more.example")!!
        assertEquals(full.selected, kept.selected)
        assertEquals(listOf("wss://more.example"), kept.extra)
    }

    @Test fun eachAccountKeepsItsOwnSet() {
        val all = mapOf(
            "alice" to Entry(listOf("wss://a.example")),
            "bob" to Entry(listOf("wss://b.example"), listOf("wss://b2.example")),
        )
        assertEquals(all, RelaysFeedRelays.decode(RelaysFeedRelays.encode(all)))
        assertEquals(emptyMap<String, Entry>(), RelaysFeedRelays.decode("not json"))
        // A stored set past the cap or with bad addresses is tidied on read.
        val messy = """{"carol":{"selected":[${(1..12).joinToString(",") { "\"r$it.example\"" }},"http://x"]}}"""
        assertEquals(10, RelaysFeedRelays.decode(messy).getValue("carol").selected.size)
    }

    @Test fun yourRelaysLeaveOutThePhonesOwn() {
        val listed = RelaysFeedRelays.listed(
            read = listOf("wss://read.example", "wss://both.example/", "ws://127.0.0.1:3355"),
            write = listOf("wss://both.example", "wss://write.example", "wss://vault.mac.example"),
            own = listOf("wss://vault.mac.example"),
        )
        assertEquals(
            listOf(
                RelaysFeedRelays.Listed("wss://read.example", read = true, write = false),
                RelaysFeedRelays.Listed("wss://both.example", read = true, write = true),
                RelaysFeedRelays.Listed("wss://write.example", read = false, write = true),
            ),
            listed,
        )
    }

    @Test fun aPickedRelayDroppedFromTheListMovesToOthers() {
        val listed = listOf(RelaysFeedRelays.Listed("wss://kept.example", true, true))
        val entry = Entry(selected = listOf("wss://kept.example", "wss://gone.example"), extra = listOf("wss://pasted.example"))
        assertEquals(listOf("wss://gone.example", "wss://pasted.example"), RelaysFeedRelays.others(entry, listed))
        assertEquals(Entry(listOf("wss://kept.example", "wss://gone.example")), RelaysFeedRelays.forget(entry, "wss://pasted.example"))
    }

    @Test fun theChipNamesOneOrCounts() {
        assertEquals("Choose relays", RelaysFeedRelays.chipLabel(emptyList()))
        assertEquals("relay.primal.net", RelaysFeedRelays.chipLabel(listOf("wss://relay.primal.net")))
        assertEquals("3 relays", RelaysFeedRelays.chipLabel(listOf("wss://a", "wss://b", "wss://c")))
    }
}
