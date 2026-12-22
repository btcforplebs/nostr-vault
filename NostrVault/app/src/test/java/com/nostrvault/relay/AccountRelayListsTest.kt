package com.nostrvault.relay

import com.nostrvault.ui.screens.settings.RelaySaveConfig
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * nostr-vault #3939: each account's relay lists are its own. The owner's stay the top-level fields (no migration),
 * an added account's are its entry; a Save stamps only what went out; the Relays page can take the published lists
 * back.
 */
class AccountRelayListsTest {

    private val owner = "npub1owner"
    private val meshign = "npub1meshign"
    private val damus = "wss://relay.damus.io"
    private val primal = "wss://relay.primal.net"
    private val land = "wss://nostr.land"
    private val wine = "wss://inbox.nostr.wine"
    private val json = Json { ignoreUnknownKeys = true }

    private val ownerOnly = HavenConfig(
        ownerNpub = owner,
        feedRelays = listOf(damus),
        blastrRelays = listOf(damus),
        dmRelays = listOf(wine),
        relayListUpdatedAt = 100,
        dmRelaysUpdatedAt = 100,
    )

    private val twoAccounts = ownerOnly.copy(
        accountNpubs = listOf(meshign),
        relayListsPerAccount = mapOf(meshign to AccountRelayLists(read = listOf(land), write = listOf(land), dms = listOf(primal))),
    )

    // ── Owner / single account: no change, no migration ───────────

    @Test fun `an old config reads back with no per-account lists and the owner's fields as they were`() {
        val old = json.decodeFromString(
            HavenConfig.serializer(),
            """{"ownerNpub":"$owner","feedRelays":["$damus"],"blastrRelays":["$damus"],"dmRelays":["$wine"],"relayListUpdatedAt":100}""",
        )
        assertTrue(old.relayListsPerAccount.isEmpty())
        assertEquals(listOf(damus), old.activeReadList)
        assertEquals(listOf(damus), old.activeWriteList)
        assertEquals(listOf(wine), old.relayListsFor(owner).dms)
        assertEquals(100L, old.relayListsFor(owner).relayListUpdatedAt)
    }

    @Test fun `the owner's view is the config itself and an owner edit writes the top-level fields`() {
        assertSame(ownerOnly, ownerOnly.relayView(owner))
        val next = ownerOnly.updatingRelays(owner) { it.copy(blastrRelays = listOf(primal)) }
        assertEquals(listOf(primal), next.blastrRelays)
        assertTrue(next.relayListsPerAccount.isEmpty())
    }

    @Test fun `an owner-only config saved again carries no per-account key`() {
        val saved = json.encodeToString(HavenConfig.serializer(), ownerOnly)
        assertFalse(saved.contains("relayListsPerAccount"))
    }

    // ── Account switch ─────────────────────────────────────────────

    @Test fun `switching to an added account reads its own lists, never the owner's`() {
        val onMeshign = twoAccounts.copy(activeAccountNpub = meshign)
        assertEquals(listOf(land), onMeshign.activeReadList)
        assertEquals(listOf(land), onMeshign.activeWriteList)
        assertEquals(listOf(land), onMeshign.readRelays)
        assertEquals(listOf(land), onMeshign.writeRelays)
        // The owner's copy is untouched: the vault relay and the owner's lists still read it.
        assertEquals(listOf(damus), onMeshign.feedRelays)
        assertEquals(listOf(damus), onMeshign.blastrRelays)
        assertEquals(listOf(wine), onMeshign.dmRelays)
        // And back.
        val back = onMeshign.copy(activeAccountNpub = null)
        assertEquals(listOf(damus), back.activeReadList)
        assertEquals(listOf(damus), back.activeWriteList)
    }

    @Test fun `an added account with no lists yet gets the app defaults, not the owner's`() {
        val fresh = ownerOnly.copy(accountNpubs = listOf(meshign), activeAccountNpub = meshign)
        assertEquals(HavenConfig.DEFAULT_READ_RELAYS, fresh.activeReadList)
        assertTrue(fresh.activeWriteList.isEmpty())
        assertEquals(RelayConfiguration.FALLBACK_WRITE_RELAYS, fresh.writeRelays)
        assertTrue(fresh.relayListsFor(meshign).dms.isEmpty())
    }

    @Test fun `an edit on the added account changes only its own entry`() {
        val next = twoAccounts.copy(activeAccountNpub = meshign).updatingRelays(meshign) {
            it.copy(blastrRelays = listOf(primal), relayListUpdatedAt = 300)
        }
        assertEquals(listOf(primal), next.relayListsFor(meshign).write)
        assertEquals(300L, next.relayListsFor(meshign).relayListUpdatedAt)
        assertEquals(listOf(damus), next.blastrRelays)
        assertEquals(100L, next.relayListUpdatedAt)
        assertEquals(meshign, next.activeAccountNpub)
    }

    @Test fun `adopting an added account's published list fills its entry only`() {
        val fresh = ownerOnly.copy(accountNpubs = listOf(meshign), activeAccountNpub = meshign)
        val next = fresh.updatingRelays(meshign) { OwnRelayList.adopting(it, listOf(land), listOf(land), 500, 1_000) }
        assertEquals(listOf(land), next.relayListsFor(meshign).read)
        assertEquals(500L, next.relayListsFor(meshign).relayListUpdatedAt)
        assertEquals(ownerOnly.feedRelays, next.feedRelays)
        assertEquals(100L, next.relayListUpdatedAt)
    }

    @Test fun `a removed account's lists are not written back`() {
        val gone = twoAccounts.copy(accountNpubs = emptyList())
        assertSame(gone, gone.updatingRelays(meshign) { it.copy(blastrRelays = listOf(primal)) })
    }

    // ── Save stamps only what went out ────────────────────────────

    private fun saveWithEdit(cfg: HavenConfig, npub: String, publishes: Boolean): HavenConfig {
        val view = cfg.relayView(npub)
        val lists = RelayMatrix.lists(view)
        val published = RelayDraft.Published(read = lists.read, write = lists.write, dms = lists.dms, relayListKnown = publishes, dmListKnown = publishes, relayListAt = 50, dmListAt = 50)
        val start = RelayDraft.start(lists, published)
        val edited = RelayDraft.add(start, primal, setOf(RelayMatrix.Job.WRITE, RelayMatrix.Job.READ))
        val plan = RelayDraft.plan(edited, "", "")!!
        return RelaySaveConfig.saved(cfg, npub, edited, plan, now = 9_000)
    }

    @Test fun `a Save that publishes leaves the stamp to the event that goes out`() {
        val saved = saveWithEdit(ownerOnly, owner, publishes = true)
        assertEquals(100L, saved.relayListUpdatedAt)
        assertNull(saved.relayListHeldAt)
        assertTrue(saved.blastrRelays.any { RelayMatrix.key(it) == RelayMatrix.key(primal) })
    }

    @Test fun `a refused publish keeps the stamp and holds the edit`() {
        val saved = saveWithEdit(ownerOnly, owner, publishes = true)
        // The signer refused: RelayMatrixViewModel's hold.
        val held = RelaySaveConfig.held(saved, owner, now = 9_001) { c, now -> c.copy(relayListHeldAt = now) }
        assertEquals(100L, held.relayListUpdatedAt)
        assertEquals(9_001L, held.relayListHeldAt)
        // So launch still adopts a published list newer than the last one that went out.
        assertTrue(OwnRelayList.adopts(held.relayListUpdatedAt, 150))
    }

    @Test fun `a refused publish on the added account keeps both accounts' stamps`() {
        val on = twoAccounts.copy(activeAccountNpub = meshign)
        val saved = saveWithEdit(on, meshign, publishes = true)
        val held = RelaySaveConfig.held(saved, meshign, now = 9_001) { c, now -> c.copy(relayListHeldAt = now) }
        assertNull(held.relayListsFor(meshign).relayListUpdatedAt)
        assertEquals(9_001L, held.relayListsFor(meshign).relayListHeldAt)
        assertEquals(100L, held.relayListUpdatedAt)
        assertNull(held.relayListHeldAt)
        assertEquals(listOf(damus), held.blastrRelays)
    }

    @Test fun `an edit kept on this device only is stamped now`() {
        val saved = saveWithEdit(ownerOnly, owner, publishes = false)
        assertEquals(9_000L, saved.relayListUpdatedAt)
    }

    // ── Repair ─────────────────────────────────────────────────────

    /** The phone in #3939: a Save stamped "now" over lists that never went out. */
    private val stuck = ownerOnly.copy(
        feedRelays = listOf(primal), blastrRelays = listOf(primal), dmRelays = listOf(primal),
        relayListUpdatedAt = 9_000, dmRelaysUpdatedAt = 9_000,
    )
    private val herLists = RelayDraft.Published(
        read = listOf(damus, land), write = listOf(damus), dms = listOf(wine, land),
        relayListKnown = true, dmListKnown = true, relayListAt = 500, dmListAt = 400,
    )

    @Test fun `the repair is offered when the stamp is after the published lists and they differ`() {
        assertTrue(RelayListRepair.offered(stuck, herLists))
        assertFalse(OwnRelayList.adopts(stuck.relayListUpdatedAt, 500))
    }

    @Test fun `repair adopts the published lists and their stamps`() {
        val repaired = stuck.updatingRelays(owner) { RelayListRepair.adopting(it, herLists) }
        assertEquals(listOf(damus, land), repaired.feedRelays)
        assertEquals(listOf(damus), repaired.blastrRelays)
        assertEquals(listOf(wine, land), repaired.dmRelays)
        assertEquals(500L, repaired.relayListUpdatedAt)
        assertEquals(400L, repaired.dmRelaysUpdatedAt)
        assertNull(repaired.relayListHeldAt)
        assertFalse(RelayListRepair.offered(repaired, herLists))
    }

    @Test fun `repair on an added account fills its own entry`() {
        val on = twoAccounts.copy(activeAccountNpub = meshign)
        val repaired = on.updatingRelays(meshign) { RelayListRepair.adopting(it, herLists) }
        assertEquals(listOf(damus, land), repaired.relayListsFor(meshign).read)
        assertEquals(listOf(wine, land), repaired.relayListsFor(meshign).dms)
        assertEquals(listOf(damus), repaired.feedRelays)
        assertEquals(listOf(wine), repaired.dmRelays)
    }

    @Test fun `no repair from an unknown lookup or when the device is in step`() {
        assertFalse(RelayListRepair.offered(stuck, herLists.copy(relayListKnown = false, dmListKnown = false)))
        assertSame(stuck, RelayListRepair.adopting(stuck, herLists.copy(relayListKnown = false, dmListKnown = false)))
        val inStep = ownerOnly.copy(relayListUpdatedAt = 500, dmRelaysUpdatedAt = 400)
        assertFalse(RelayListRepair.offered(inStep, herLists))
    }

    // ── Owner-run relays never blast an added account's note (Tron review of #3944) ──

    private val stranger = "npub1stranger"

    @Test fun `only the owner's notes go out through this phone's relay and the vaults`() {
        assertTrue(twoAccounts.ownRelayBlasts(owner))
        assertFalse(twoAccounts.ownRelayBlasts(meshign))
        assertTrue("a rebroadcast while the owner is active goes out on the owner's list", twoAccounts.ownRelayBlasts(stranger))
        val second = twoAccounts.copy(activeAccountNpub = meshign)
        assertTrue(second.ownRelayBlasts(owner))
        assertFalse("whichever account is shown", second.ownRelayBlasts(meshign))
        assertFalse("a rebroadcast on the added account goes out on its list", second.ownRelayBlasts(stranger))
        assertTrue("an owner-only phone is unchanged", ownerOnly.ownRelayBlasts(owner))
    }

    @Test fun `an added account's write list carries each Desktop Vault pulled, never plain`() {
        val vaults = twoAccounts.copy(
            desktopVaultsSlot = "",
            desktopVaults = listOf(DesktopVault(id = "a", httpsURL = "https://a.example.com", order = 0)),
        )
        assertEquals("the owner's sends keep the plain Vault first", listOf("wss://a.example.com", damus), vaults.activeBlastrRelays)
        val second = vaults.copy(activeAccountNpub = meshign)
        assertEquals(listOf("wss://a.example.com?pulled=1", land), second.activeBlastrRelays)
        val listsItself = second.copy(
            relayListsPerAccount = mapOf(meshign to AccountRelayLists(write = listOf("wss://A.example.com/", land))),
        )
        assertEquals("a Vault on its own list goes in pulled too", listOf("wss://a.example.com?pulled=1", land), listsItself.activeBlastrRelays)
        assertEquals(listOf("wss://a.example.com?pulled=1") + RelayConfiguration.FALLBACK_WRITE_RELAYS, second.copy(relayListsPerAccount = emptyMap()).activeBlastrRelays)
    }

    @Test fun `an event goes out on its author's list, whichever account is active`() {
        val vaults = twoAccounts.copy(
            desktopVaultsSlot = "",
            desktopVaults = listOf(DesktopVault(id = "a", httpsURL = "https://a.example.com", order = 0)),
        )
        val second = vaults.copy(activeAccountNpub = meshign)
        assertEquals("the owner's list Saved while B is active: none of B's relays", listOf("wss://a.example.com", damus), second.blastrRelaysForAuthor(owner))
        assertEquals("B's note after a switch to the owner: B's list, Vault pulled", listOf("wss://a.example.com?pulled=1", land), vaults.blastrRelaysForAuthor(meshign))
        assertEquals("someone else's event goes out on the active account's list", second.activeBlastrRelays, second.blastrRelaysForAuthor(stranger))
        assertEquals(vaults.activeBlastrRelays, vaults.blastrRelaysForAuthor(null))
        assertEquals("the owner's sends are unchanged", vaults.activeBlastrRelays, vaults.blastrRelaysForAuthor(owner))
    }
}
