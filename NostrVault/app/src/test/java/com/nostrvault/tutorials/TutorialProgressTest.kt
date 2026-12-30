package com.nostrvault.tutorials

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** Same cases as iOS `TutorialProgressTests`, so the two apps keep one set of rules. */
class TutorialProgressTest {
    private class MemoryStore : TutorialStore {
        val values = mutableMapOf<String, String>()
        override fun getString(key: String) = values[key]
        override fun putString(key: String, value: String?) {
            if (value == null) values.remove(key) else values[key] = value
        }
    }

    private val alice = "a".repeat(64)
    private val bob = "b".repeat(64)

    @Test fun fillYourVaultStartsFirstAndAloneOnScreen() {
        val p = TutorialProgress(MemoryStore())
        assertTrue(p.startIfEligible(TutorialID.FILL_YOUR_VAULT, alice))
        assertFalse(p.startIfEligible(TutorialID.FEEDS, alice))
        assertEquals(TutorialID.FILL_YOUR_VAULT, p.active)
    }

    @Test fun pageTutorialsWaitForFillYourVault() {
        val p = TutorialProgress(MemoryStore())
        assertFalse(p.startIfEligible(TutorialID.FEEDS, alice))
        assertNull(p.active)
    }

    /** Skipping counts the same as finishing for the gate, and every page
     *  still starts its own tutorial in the same launch, one at a time. */
    @Test fun eachPageStartsItsTutorialInTheSameLaunch() {
        val p = TutorialProgress(MemoryStore())
        p.startIfEligible(TutorialID.FILL_YOUR_VAULT, alice)
        p.skip(TutorialID.FILL_YOUR_VAULT, alice)
        assertNull(p.active)
        assertTrue(p.startIfEligible(TutorialID.FEEDS, alice))
        assertFalse(p.startIfEligible(TutorialID.VAULT, alice))

        p.skip(TutorialID.FEEDS, alice)
        assertTrue(p.startIfEligible(TutorialID.VAULT, alice))
        assertEquals(TutorialID.VAULT, p.active)
    }

    /** Fill your vault's "built" card is up after it's done: nothing starts
     *  over it until it's put away. */
    @Test fun heldStopsPageTutorials() {
        val p = TutorialProgress(MemoryStore())
        p.startIfEligible(TutorialID.FILL_YOUR_VAULT, alice)
        p.finish(TutorialID.FILL_YOUR_VAULT, alice)
        p.held = true
        assertFalse(p.startIfEligible(TutorialID.FEEDS, alice))

        p.held = false
        assertTrue(p.startIfEligible(TutorialID.FEEDS, alice))
    }

    @Test fun finishedNeverStartsAgainOnItsOwn() {
        val store = MemoryStore()
        val p = TutorialProgress(store)
        p.startIfEligible(TutorialID.FILL_YOUR_VAULT, alice)
        p.finish(TutorialID.FILL_YOUR_VAULT, alice)
        assertEquals(TutorialStatus.DONE, p.status(TutorialID.FILL_YOUR_VAULT, alice))
        assertFalse(TutorialProgress(store).startIfEligible(TutorialID.FILL_YOUR_VAULT, alice))
    }

    @Test fun scopes() {
        val store = MemoryStore()
        val p = TutorialProgress(store)
        p.finish(TutorialID.FILL_YOUR_VAULT, alice)
        p.finish(TutorialID.FEEDS, alice)
        assertEquals(TutorialStatus.NOT_STARTED, p.status(TutorialID.FILL_YOUR_VAULT, bob))
        assertEquals(TutorialStatus.DONE, p.status(TutorialID.FEEDS, bob))
        assertTrue(TutorialProgress(store).startIfEligible(TutorialID.FILL_YOUR_VAULT, bob))
    }

    @Test fun replayKeepsStatus() {
        val p = TutorialProgress(MemoryStore())
        p.finish(TutorialID.FEEDS, alice)
        p.replay(TutorialID.FEEDS)
        assertEquals(TutorialID.FEEDS, p.active)
        assertEquals(TutorialStatus.DONE, p.status(TutorialID.FEEDS, alice))
    }

    @Test fun resetAll() {
        val p = TutorialProgress(MemoryStore())
        p.finish(TutorialID.FILL_YOUR_VAULT, alice)
        p.skip(TutorialID.FEEDS, alice)
        p.resetAll(alice)
        assertTrue(TutorialID.entries.all { p.status(it, alice) == TutorialStatus.NOT_STARTED })
    }

    @Test fun noAccountDoesNothing() {
        val store = MemoryStore()
        val p = TutorialProgress(store)
        assertFalse(p.startIfEligible(TutorialID.FILL_YOUR_VAULT, ""))
        p.finish(TutorialID.FEEDS, "")
        assertTrue(store.values.isEmpty())
    }

    @Test fun otherVersionsReadAsNotStarted() {
        val store = MemoryStore()
        val p = TutorialProgress(store)
        val key = TutorialProgress.key(TutorialID.FEEDS, alice)
        store.values[key] = "done@${TutorialID.FEEDS.version}"
        assertEquals(TutorialStatus.DONE, p.status(TutorialID.FEEDS, alice))
        store.values[key] = "done@${TutorialID.FEEDS.version + 1}"
        assertEquals(TutorialStatus.NOT_STARTED, p.status(TutorialID.FEEDS, alice))
        store.values[key] = "done"
        assertEquals(TutorialStatus.NOT_STARTED, p.status(TutorialID.FEEDS, alice))
    }

    /** Same keys and values as iOS. */
    @Test fun storageKeysMatchIos() {
        assertEquals("tutorial.fill-your-vault.$alice", TutorialProgress.key(TutorialID.FILL_YOUR_VAULT, alice))
        assertEquals("tutorial.feeds", TutorialProgress.key(TutorialID.FEEDS, alice))
        assertEquals("tutorial.wallet-connect", TutorialProgress.key(TutorialID.WALLET_CONNECT, alice))
        assertEquals("tutorial.pocket-relay", TutorialProgress.key(TutorialID.POCKET_RELAY, alice))
    }

    @Test fun feedsCardsPointAtTheTwoCorners() {
        assertEquals(
            listOf(TutorialContent.FEED_PICKER, TutorialContent.FEED_TOOLBAR, TutorialContent.FEED_TOOLBAR),
            TutorialContent.feeds.map { it.anchor },
        )
    }

    /** Vault in Your Pocket points at the relay card, its activity, then its address. */
    @Test fun pocketRelayCardsPointAtTheDashboard() {
        assertEquals(
            listOf(TutorialContent.RELAY_STATUS, TutorialContent.RELAY_ACTIVITY, TutorialContent.RELAY_ADDRESS),
            TutorialContent.pocketRelay.map { it.anchor },
        )
    }

    /** The WoT tutorial points at the globe, the magnifier, the layer menu, then the flip to Web of Relays. */
    @Test fun wotCardsPointAtTheWotTab() {
        assertEquals(
            listOf(
                TutorialContent.WOT_GLOBE, TutorialContent.WOT_SEARCH, TutorialContent.WOT_LAYERS,
                TutorialContent.WOT_FLIP,
            ),
            TutorialContent.wot.map { it.anchor },
        )
    }

    /** Flipping to your relays from the card that says to finishes the
     *  tutorial; from an earlier card it stays up for the way back. */
    @Test fun flippingFromTheLastWotCardFinishes() {
        TutorialCenter.replay(TutorialID.WOT)
        repeat(TutorialContent.wot.size - 1) {
            TutorialCenter.flippedToRelays(alice)
            assertTrue(TutorialCenter.isActive(TutorialID.WOT))
            TutorialCenter.next(alice)
        }
        val saves = TutorialCenter.saves.value
        TutorialCenter.flippedToRelays(alice)
        assertNull(TutorialCenter.active.value)
        assertEquals(saves + 1, TutorialCenter.saves.value)
        // Another tutorial's last card is not about the flip.
        TutorialCenter.replay(TutorialID.VAULT)
        TutorialCenter.next(alice)
        TutorialCenter.flippedToRelays(alice)
        assertTrue(TutorialCenter.isActive(TutorialID.VAULT))
        TutorialCenter.leave(TutorialID.VAULT)
    }

    /** Your vault points at the dropdown pill, then the Vault button. */
    @Test fun vaultCardsPointAtThePillThenTheButton() {
        assertEquals(
            listOf(TutorialContent.VAULT_MODES, TutorialContent.VAULT_RELAY),
            TutorialContent.vault.map { it.anchor },
        )
    }

    /** Every tutorial has cards on Android now (iOS: the iPhone/iPad build). */
    @Test fun everyTutorialIsAvailable() {
        TutorialID.entries.forEach { assertTrue(it.name, it.isAvailable) }
        listOf(TutorialID.FEEDS, TutorialID.POCKET_RELAY).forEach {
            assertEquals(it.name, 3, it.steps.size)
        }
        // Zeus' setup, card by card, ending on Paste link from Zeus (no test zap).
        assertEquals(
            List(5) { TutorialContent.WALLET_EMPTY } + TutorialContent.WALLET_CONNECT_BUTTON,
            TutorialID.WALLET_CONNECT.steps.map { it.anchor },
        )
        assertEquals(2, TutorialID.VAULT.steps.size) // the pill and the Vault button
        assertTrue(TutorialID.FILL_YOUR_VAULT.steps.isEmpty()) // its guide is FillYourFeedOverlay
    }

    /** The "Next: …" chain, in the iOS order. */
    @Test fun nextFollowsTheIosOrder() {
        assertEquals(TutorialID.FEEDS, TutorialID.FILL_YOUR_VAULT.next)
        assertEquals(TutorialID.WOT, TutorialID.FEEDS.next)
        assertEquals(TutorialID.VAULT, TutorialID.WOT.next)
        assertEquals(TutorialID.POCKET_RELAY, TutorialID.VAULT.next)
        assertEquals(TutorialID.WALLET_CONNECT, TutorialID.POCKET_RELAY.next)
        assertNull(TutorialID.WALLET_CONNECT.next)
        assertNull(TutorialID.IMPORT_TOUR.next)
    }

    /** The vault is a personal relay and media server, not a "pocket relay"
     *  (nostr-vault Tutorial thread 2026-10-09). */
    @Test fun noCopySaysPocketRelay() {
        TutorialID.entries.forEach { id ->
            val text = (listOf(id.title, id.summary) + id.steps.flatMap { listOf(it.title, it.body) })
                .joinToString(" ").lowercase()
            assertFalse(id.name, text.contains("pocket relay"))
        }
    }

    /** Tips use the user words (Vault, Home vault, Relays, Media servers,
     *  Mesh, My Devices) and never claim nobody else can reach the vault:
     *  your own devices in My Devices can (nv-tutorial 2026-10-31). */
    @Test fun copyUsesTheGlossary() {
        TutorialID.entries.forEach { id ->
            val text = (listOf(id.title, id.summary) + id.steps.flatMap { listOf(it.title, it.body) })
                .joinToString(" ").lowercase()
            listOf("can connect to it", "blossom", "fips", "personal relay", "in your pocket").forEach { word ->
                assertFalse("${id.name}: $word", text.contains(word))
            }
        }
    }

    /** Setup and the widget use the same words as the tips: what the user
     *  sees there never says Blossom, FIPS or personal relay (nv-tutorial
     *  2026-11-01). Reads the shipped sources and strings from this checkout. */
    @Test fun setupAndWidgetCopyUsesTheGlossary() {
        val shown = mutableListOf<Pair<String, String>>()
        // Literal prose (anything with a space: URLs, folder names and
        // identifiers have none) in the setup screens and widget code.
        val literal = Regex(""""((?:[^"\\\n]|\\.)* (?:[^"\\\n]|\\.)*)"""")
        val dirs = listOf("src/main/java/com/nostrvault/ui/screens/setupwizard", "src/main/java/com/nostrvault/widget")
        val files = dirs.flatMap { File(it).listFiles { f -> f.extension == "kt" }.orEmpty().toList() }
        assertTrue("setup and widget sources not found under ${File(".").absolutePath}", files.size > 5)
        files.forEach { file ->
            file.readLines().forEach { line ->
                val code = line.trim()
                if (code.startsWith("//") || code.startsWith("*") || code.contains("Log.")) return@forEach
                literal.findAll(line).forEach { shown += file.name to it.groupValues[1] }
            }
        }
        // Widget names and descriptions in the string resources.
        val resource = Regex("""<string name="(widget_\w+)">([^<]*)</string>""")
        resource.findAll(File("src/main/res/values/strings.xml").readText())
            .forEach { shown += it.groupValues[1] to it.groupValues[2] }
        assertTrue(shown.size > 50)

        shown.forEach { (place, text) ->
            listOf("can connect to it", "blossom", "fips", "personal relay", "in your pocket").forEach { word ->
                assertFalse("$place: $word in \"$text\"", text.lowercase().contains(word))
            }
        }
    }

    @Test fun importTourCoversVaultAndPocketRelay() {
        val progress = TutorialProgress(MemoryStore())
        progress.skip(TutorialID.IMPORT_TOUR, alice)
        assertEquals(TutorialStatus.NOT_STARTED, progress.status(TutorialID.VAULT, alice))

        progress.finish(TutorialID.IMPORT_TOUR, alice)
        assertEquals(TutorialStatus.DONE, progress.status(TutorialID.VAULT, alice))
        assertEquals(TutorialStatus.DONE, progress.status(TutorialID.POCKET_RELAY, alice))
    }

    /** Covering never overwrites a status someone already chose. */
    @Test fun coverKeepsAnEarlierSkip() {
        val progress = TutorialProgress(MemoryStore())
        progress.skip(TutorialID.VAULT, alice)
        progress.finish(TutorialID.IMPORT_TOUR, alice)
        assertEquals(TutorialStatus.SKIPPED, progress.status(TutorialID.VAULT, alice))
    }

    /** The import tour runs in setup, before Fill your vault has a say. */
    @Test fun importTourDoesNotWaitForFillYourVault() {
        assertTrue(TutorialProgress(MemoryStore()).startIfEligible(TutorialID.IMPORT_TOUR, alice))
    }

    @Test fun importTourKey() {
        assertEquals("tutorial.import-tour", TutorialProgress.key(TutorialID.IMPORT_TOUR, alice))
        assertEquals(5, TutorialContent.importTour.size)
        assertTrue(TutorialContent.importTour.all { it.anchor == null })
        assertTrue(TutorialID.IMPORT_TOUR.isAvailable)
    }
}
