package com.nostrvault.ui.screens.profile

import androidx.lifecycle.SavedStateHandle
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.FeedNote
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.DMService
import com.nostrvault.service.FeedService
import com.nostrvault.service.NostrService
import com.nostrvault.service.OlderRequest
import com.nostrvault.service.PendingPostManager
import com.nostrvault.service.ProfileEngagementStore
import com.nostrvault.service.WalletStatus
import com.nostrvault.service.fetchOpenedProfile
import com.nostrvault.service.hidesDeleted
import com.nostrvault.service.profileRelayUrls
import com.nostrvault.service.withoutDeletedNotes
import com.nostrvault.service.relayloading.LoadResult
import com.nostrvault.service.relayloading.engineProfileRelayUrls
import com.nostrvault.service.relayloading.engineRunning
import com.nostrvault.service.relayloading.loadProfileFromEngine
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkConstructor
import io.mockk.mockkStatic
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow

/** Whose profile the tests open. */
internal val PERSON = "b".repeat(64)
internal const val DAY = 86_400L
/** 2026-12-20, the newest post in these tests. */
internal const val TOP = 1_797_724_800L

internal fun post(at: Long, by: String = PERSON, tag: String = "", tags: List<List<String>> = emptyList()): FeedNote =
    FeedNote.fromEvent(id = "$tag$at".padStart(64, '0'), pubkey = by, content = "x", tags = tags, createdAt = at, kind = 1, verify = { true })

internal val FeedNote.at get() = createdAt.time / 1000

/** A relay as NIP-01 has it: newest first, `until` inclusive, `limit` 50. */
internal class TestRelay(val url: String, var posts: List<FeedNote>, var tagged: List<FeedNote> = emptyList()) {
    /** Refuses or never answers: older pages end missed, the opening one as a dropped socket. */
    var dead = false
    /** Answers its first filter only this many posts long, then goes quiet (no EOSE). */
    var cutAfter: Int? = null
    /** With the engine: not open at first, only once the app asks their own relays. */
    var late = false
    /** Its older pages say nothing until [ProfileScreenRig.release]. */
    var holds = false
    val asked = mutableListOf<Long>()
    fun page(from: List<FeedNote>, until: Long) = from.filter { it.at <= until }.sortedByDescending { it.at }.take(ProfileRelayCursors.PAGE_LIMIT)
}

/** The whole view model over [relays]: the streams it opens are played by these. */
internal class ProfileScreenRig(
    val relays: List<TestRelay>, cached: List<FeedNote> = emptyList(),
    /** The relay engine is running and answers a page from this `until`. */
    private val engine: ((Long) -> LoadResult?)? = null,
) {
    var opened = 0
        private set
    var pages = 0
        private set
    private var live: Callbacks? = null

    private class Callbacks {
        var closed = false
        val open = mutableListOf<TestRelay>()
        var onNote: ((FeedNote) -> Unit)? = null
        var onTagged: ((FeedNote) -> Unit)? = null
        var onSeen: ((String, Long, Boolean) -> Unit)? = null
        var onEose: ((String, String) -> Unit)? = null
        var onMissed: ((String, String) -> Unit)? = null
        var onFailed: ((String, Boolean) -> Unit)? = null
    }

    private fun Callbacks.send(r: TestRelay, notes: List<FeedNote>) = notes.forEach {
        if (it.pubkey == PERSON) { onSeen?.invoke(r.url, it.at, false); onNote?.invoke(it) }
        else { onSeen?.invoke(r.url, it.at, true); onTagged?.invoke(it) }
    }

    private fun Callbacks.older(r: TestRelay, from: List<FeedNote>, until: Long, sub: String) {
        r.asked += until
        if (r.holds) { held += { if (r.dead) onMissed?.invoke(sub, r.url) else send(r, r.page(from, until)); onEose?.invoke(sub, r.url) }; return }
        val cut = r.cutAfter
        if (r.dead || cut != null) {
            if (!r.dead) send(r, r.page(from, until).take(cut!!))
            onMissed?.invoke(sub, r.url)
        } else send(r, r.page(from, until))
        onEose?.invoke(sub, r.url)
    }

    private fun stream(): NostrService.ProfileStream {
        val cb = Callbacks()
        val s = mockk<NostrService.ProfileStream>(relaxed = true)
        every { s.pubkey } returns PERSON
        every { s.onNote = any() } answers { cb.onNote = firstArg() }
        every { s.onTagged = any() } answers { cb.onTagged = firstArg() }
        every { s.onSeen = any() } answers { cb.onSeen = firstArg() }
        every { s.onEose = any() } answers { cb.onEose = firstArg() }
        every { s.onOlderMissed = any() } answers { cb.onMissed = firstArg() }
        every { s.onRelayFailed = any() } answers { cb.onFailed = firstArg() }
        every { s.close() } answers { cb.closed = true }
        every { s.start() } answers { opens(cb) }
        every { s.loadOlder(any()) } answers { page(cb, "older-", { it.posts }, firstArg()) }
        every { s.loadOlderTagged(any()) } answers { page(cb, "older-tagged-", { it.tagged }, firstArg()) }
        return s
    }

    private fun opens(cb: Callbacks) {
        opened++; live = cb
        for (r in relays) if (!r.late) opens(cb, r)
    }

    private fun opens(cb: Callbacks, r: TestRelay) {
        cb.open += r
        if (r.dead) { cb.onFailed?.invoke(r.url, true); return }
        cb.send(r, r.page(r.posts, Long.MAX_VALUE)); cb.send(r, r.page(r.tagged, Long.MAX_VALUE))
        cb.onEose?.invoke("profile-$opened", r.url)
    }

    private fun page(cb: Callbacks, prefix: String, notes: (TestRelay) -> List<FeedNote>, untilFor: (String) -> Long?): OlderRequest {
        val sub = "$prefix${++pages}"
        val asked = if (cb.closed) emptyList() else cb.open.mapNotNull { r -> untilFor(r.url)?.let { r to it } }
        asked.forEach { (r, until) -> cb.older(r, notes(r), until, sub) }
        return OlderRequest(sub, asked.size)
    }

    /** With the engine the page builds its own stream: the real one, its sockets played by [relays]. */
    private fun playEngine(answer: (Long) -> LoadResult?) {
        mockkStatic("com.nostrvault.service.relayloading.EngineFollowingKt")
        every { engineRunning() } returns true
        mockkStatic("com.nostrvault.service.relayloading.EngineProfileKt")
        every { any<NostrService>().engineProfileRelayUrls(any()) } answers { this@ProfileScreenRig.relays.filter { !it.late }.map { it.url } }
        coEvery { loadProfileFromEngine(any(), any(), any()) } answers { answer(secondArg()) }
        mockkConstructor(NostrService.ProfileStream::class)
        // Only the newest stream is ever open; setting onNote is the first thing done to one.
        var cb = Callbacks()
        every { anyConstructed<NostrService.ProfileStream>().onNote = any() } answers { cb = Callbacks().apply { onNote = firstArg() } }
        every { anyConstructed<NostrService.ProfileStream>().onTagged = any() } answers { cb.onTagged = firstArg() }
        every { anyConstructed<NostrService.ProfileStream>().onSeen = any() } answers { cb.onSeen = firstArg() }
        every { anyConstructed<NostrService.ProfileStream>().onEose = any() } answers { cb.onEose = firstArg() }
        every { anyConstructed<NostrService.ProfileStream>().onOlderMissed = any() } answers { cb.onMissed = firstArg() }
        every { anyConstructed<NostrService.ProfileStream>().onRelayFailed = any() } answers { cb.onFailed = firstArg() }
        every { anyConstructed<NostrService.ProfileStream>().start() } answers { opens(cb) }
        every { anyConstructed<NostrService.ProfileStream>().close() } answers { cb.closed = true }
        every { anyConstructed<NostrService.ProfileStream>().addRelays(any()) } answers { relays.filter { it.url in firstArg<List<String>>() && it !in cb.open }.forEach { opens(cb, it) } }
        every { anyConstructed<NostrService.ProfileStream>().loadOlder(any()) } answers { page(cb, "older-", { it.posts }, firstArg()) }
        every { anyConstructed<NostrService.ProfileStream>().loadOlderTagged(any()) } answers { page(cb, "older-tagged-", { it.tagged }, firstArg()) }
    }

    private val held = mutableListOf<() -> Unit>()
    /** The oldest page still held is answered, or missed by a [TestRelay.dead] relay. */
    fun release() = held.removeAt(0).invoke()

    /** A post that comes in while the page is open. */
    fun arrives(r: TestRelay, note: FeedNote) { live?.takeIf { !it.closed }?.send(r, listOf(note)) }

    val model: ProfileViewModel by lazy {
        // Their name and picture, not what these tests are about.
        mockkStatic("com.nostrvault.service.NostrServiceOpenedProfileKt")
        every { any<NostrService>().fetchOpenedProfile(any()) } returns Unit
        mockkStatic("com.nostrvault.service.FeedServiceDeletedNotesKt")
        every { any<FeedService>().hidesDeleted(any()) } returns false
        every { any<FeedService>().withoutDeletedNotes(any()) } answers { secondArg() }
        mockkStatic("com.nostrvault.service.NostrServiceLookupsKt")
        every { any<NostrService>().profileRelayUrls(any()) } answers { this@ProfileScreenRig.relays.map { it.url } }
        val config = mockk<ConfigStore>(relaxed = true) {
            every { config } returns MutableStateFlow(if (this@ProfileScreenRig.relays.any { it.url == OWN }) HavenConfig(ownerNpub = "npub1me") else HavenConfig())
            every { activeAccountHexPubkey } returns MutableStateFlow("c".repeat(64))
        }
        engine?.let(::playEngine)
        val nostr = mockk<NostrService>(relaxed = true) {
            every { configStore } returns config
            every { profiles } returns MutableStateFlow(emptyMap())
            every { outboxRelays } returns MutableStateFlow(mapOf(PERSON to this@ProfileScreenRig.relays.map { it.url }))
            every { activeHexPubkey } returns "c".repeat(64)
            every { profileStream(PERSON) } answers { stream() }
        }
        val feed = mockk<FeedService>(relaxed = true) {
            every { notes } returns MutableStateFlow(cached)
            every { followedPubkeys } returns MutableStateFlow(emptyList<String>())
            every { webTrustSet } returns MutableStateFlow(setOf(FRIEND))
            every { quotedNotes } returns MutableStateFlow(emptyMap())
            every { noteStats } returns MutableStateFlow(emptyMap())
            every { likedEventIds } returns MutableStateFlow(emptySet())
            every { repostedEventIds } returns MutableStateFlow(emptySet())
            every { optimisticNote } returns MutableSharedFlow()
            every { blockedHexForActiveAccount() } returns emptySet<String>()
        }
        ProfileViewModel(
            SavedStateHandle(mapOf("pubkey" to PERSON)), nostr, feed,
            mockk<PendingPostManager>(relaxed = true) { every { withdrawn } returns MutableSharedFlow() },
            mockk(relaxed = true), config,
            mockk<ProfileEngagementStore>(relaxed = true) { every { ledgers } returns MutableStateFlow(emptyMap()) },
            mockk(relaxed = true), mockk(relaxed = true), mockk(relaxed = true), mockk(relaxed = true),
            mockk<DMService>(relaxed = true) { every { totalUnreadCountFlow } returns MutableStateFlow(0) },
            mockk<WalletStatus>(relaxed = true),
        )
    }

    fun shown() = model.profileNotes.value.map { it.at }
    fun taggedShown() = model.taggedNotes.value.map { it.at }

    companion object {
        val FRIEND = "f".repeat(64)
        /** This phone's own relay. */
        const val OWN = "ws://127.0.0.1:3355"
    }
}
