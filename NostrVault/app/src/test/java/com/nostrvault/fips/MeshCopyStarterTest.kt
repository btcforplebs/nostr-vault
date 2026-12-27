package com.nostrvault.fips

import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * B hands the signed start to the engine (StartCopyFromC), which makes the start call and fetches; nothing waits
 * in a file for a reader that never comes (Tron, #1784). A cut copy resumes and a copied device gets a catch-up.
 */
class MeshCopyStarterTest {
    private val peer = "npub1" + "a".repeat(58)
    private val link = "ws://127.0.0.1:41234/" + "t".repeat(32)
    private var now = 1_767_000_000L

    private class FakeEngine : MeshCopyStarter.Engine {
        val starts = mutableListOf<Triple<String, String, String>>()
        val syncs = mutableListOf<Pair<String, String>>()
        val filesToo = mutableListOf<Boolean>()
        val answers = ArrayDeque<Int>()
        var refused = emptyList<String>()
        override fun refusedPeers() = refused
        override fun startCopyFrom(peer: String, base: String, startAuth: String): Int {
            starts += Triple(peer, base, startAuth)
            return answers.removeFirstOrNull() ?: MeshCopyV2.RUN_STARTED
        }
        override fun copySync(peer: String, base: String, filesToo: Boolean): Int {
            syncs += peer to base
            this.filesToo += filesToo
            return MeshCopyV2.RUN_STARTED
        }
    }

    private class MemoryStore(var r: MeshCopyV2.Record = MeshCopyV2.Record()) : MeshCopyStarter.RecordStore {
        override fun load() = r
        override fun save(r: MeshCopyV2.Record) { this.r = r }
    }

    private val engine = FakeEngine()
    private val store = MemoryStore()
    private val signed = mutableListOf<List<List<String>>>()
    private var setupDone = true

    /** What the link dial answers (null: no link to the other device). */
    private var linkFor: () -> String? = { link }

    private var linkForPeer: (String) -> String? = { linkFor() }
    private var screen = true
    private var pairedNow = true
    private val answered = "COPY stage=fetching part=notes bytes=20/100 items=0/1 source=mesh"
    private val done = "COPY stage=done part=- bytes=0/0 items=5/5 source=mesh"

    private fun TestScope.starter(on: kotlinx.coroutines.CoroutineScope = this, clock: () -> Long = { now }) = MeshCopyStarter(
        link = { linkForPeer(it) },
        sign = { tags -> signed += tags; "c2lnbmVk" },
        engine = engine,
        records = store,
        setupDone = { setupDone },
        scope = on,
        nowS = clock,
        io = StandardTestDispatcher(testScheduler),
        paired = { pairedNow },
        onScreen = { screen },
        filesToo = { filesToo },
        deviceName = { if (it == peer) "Studio Mac" else "" },
    )
    private var filesToo = true

    @Test
    fun `a first copy stopped on a refused token starts again on reconnect with a fresh mesh-key start`() = runTest {
        val s = starter()
        engine.refused = listOf(peer)
        s.reconnectNow()
        assertEquals(listOf(Triple(peer, link.replaceFirst("ws://", "http://"), "c2lnbmVk")), engine.starts)
        assertEquals(1, signed.size)
        assertEquals(MeshCopyV2.Record.Pending(peer, "Studio Mac", freshStart = true), store.r.pending)
        assertTrue("no catch-up instead", engine.syncs.isEmpty())
    }

    @Test
    fun `a refused device is not restarted before setup or once copied`() = runTest {
        val s = starter()
        engine.refused = listOf(peer)
        setupDone = false
        s.reconnectNow()
        assertTrue(engine.starts.isEmpty())
        setupDone = true
        store.r = MeshCopyV2.Record(copied = mapOf(peer to now))
        val copied = starter()
        copied.reconnectNow()
        assertTrue("a copied device gets catch-ups, not a new first copy", engine.starts.isEmpty())
    }

    @Test
    fun `the start goes to the engine with the signed proof and the link's secret path`() = runTest {
        val s = starter()
        assertEquals(MeshCopyStarter.Result.Started, s.start(peer, link, "Studio Mac"))
        assertEquals(listOf(Triple(peer, link.replaceFirst("ws://", "http://"), "c2lnbmVk")), engine.starts)
        // Signed for the base only (the link secret never leaves this phone), for A's mesh npub, no device tag.
        assertEquals(
            listOf(listOf("u", "http://127.0.0.1:41234/copy/v2/start"), listOf("method", "POST"), listOf("p", peer)),
            signed.single(),
        )
        // Kept until the other device answers; then the engine holds the token and a cut copy resumes without a new proof.
        assertEquals(MeshCopyV2.Record.Pending(peer, "Studio Mac", freshStart = true), store.r.pending)
        s.onLogLine(answered)
        assertEquals(MeshCopyV2.Record.Pending(peer, "Studio Mac", freshStart = false), store.r.pending)
    }

    @Test
    fun `a relay still coming up is retried, with a fresh signature each time`() = runTest {
        val s = starter()
        engine.answers += listOf(MeshCopyV2.RUN_RELAY_NOT_RUNNING, MeshCopyV2.RUN_RELAY_NOT_RUNNING)
        assertEquals(MeshCopyStarter.Result.Started, s.start(peer, link, "Studio Mac"))
        assertEquals(3, engine.starts.size)
        assertEquals(3, signed.size)
    }

    @Test
    fun `a signer that says no hands nothing to the engine`() = runTest {
        val s = MeshCopyStarter({ link }, { null }, engine, store, { true }, this, { now })
        assertEquals("auth_refused", (s.start(peer, link, "Studio Mac") as MeshCopyStarter.Result.Failed).code)
        assertTrue(engine.starts.isEmpty())
    }

    @Test
    fun `a cut copy resumes on reconnect with the engine's token, not a new start`() = runTest {
        val s = starter()
        s.start(peer, link, "Studio Mac")
        s.onLogLine(answered)
        s.onLogLine("COPY stage=failed part=notes bytes=10/100 items=0/1 source=mesh error=unreachable")
        s.reconnectNow()
        assertEquals("", engine.starts.last().third)
        assertEquals(2, engine.starts.size)
        assertEquals(1, signed.size)
    }

    @Test
    fun `a damaged copy starts over on reconnect with a fresh signed start`() = runTest {
        val s = starter()
        s.start(peer, link, "Studio Mac")
        s.onLogLine("COPY stage=failed part=notes bytes=10/100 items=0/1 source=mesh error=hash_mismatch")
        s.reconnectNow()
        assertEquals("c2lnbmVk", engine.starts.last().third)
    }

    @Test
    fun `a done copy is kept and the device gets a catch-up once due`() = runTest {
        val s = starter()
        s.start(peer, link, "Studio Mac")
        s.onLogLine("COPY stage=done part=- bytes=0/0 items=5/5 source=mesh")
        assertNull(store.r.pending)
        s.reconnectNow()
        assertTrue("not due yet", engine.syncs.isEmpty())
        now += MeshCopyV2.SYNC_EVERY_S
        setupDone = false
        s.reconnectNow()
        assertTrue("no catch-up before setup is done", engine.syncs.isEmpty())
        setupDone = true
        s.reconnectNow()
        assertEquals(listOf(peer to link.replaceFirst("ws://", "http://")), engine.syncs)
        assertEquals("stamped when it ends, not when it starts", now - MeshCopyV2.SYNC_EVERY_S, store.r.copied[peer])
        assertEquals("a full copy catches up on files too", listOf(true), engine.filesToo)
        now += 60
        s.onLogLine("COPY stage=done part=- bytes=0/0 items=5/5 source=mesh")
        assertEquals(now, store.r.copied[peer])
    }

    @Test
    fun `a catch-up cut short stays due and runs again at the next reconnect`() = runTest {
        val s = starter()
        s.start(peer, link, "Studio Mac")
        s.onLogLine("COPY stage=done part=- bytes=0/0 items=5/5 source=mesh")
        val copiedAt = now
        now += MeshCopyV2.SYNC_EVERY_S
        s.reconnectNow()
        assertEquals(1, engine.syncs.size)
        // The app left and the link closed under it (LogePhone, 2026-11-23).
        s.onLogLine("COPY stage=failed part=- bytes=0/0 items=0/0 source=mesh error=unreachable")
        assertEquals(copiedAt, store.r.copied[peer])
        now += 60
        s.reconnectNow()
        assertEquals("tried again, not 15 min to an hour later", 2, engine.syncs.size)
    }

    @Test
    fun `a light phone's catch-up is notes only`() = runTest {
        val s = starter()
        s.start(peer, link, "Studio Mac")
        s.onLogLine("COPY stage=done part=- bytes=0/0 items=5/5 source=mesh")
        now += MeshCopyV2.SYNC_EVERY_S
        filesToo = false
        s.reconnectNow()
        assertEquals(listOf(false), engine.filesToo)
    }

    @Test
    fun `a stop leaves nothing to retry`() = runTest {
        val s = starter()
        s.start(peer, link, "Studio Mac")
        s.onLogLine("COPY stage=failed part=- bytes=1000/1092993024 items=0/0 source=mesh error=needs_space")
        assertNull(store.r.pending)
        s.reconnectNow()
        assertEquals(1, engine.starts.size)
    }

    @Test
    fun `the record survives a restart and holds no token or address`() {
        val r = MeshCopyV2.Record(MeshCopyV2.Record.Pending(peer, "Studio Mac", true), mapOf("npub1b" to 5L))
        val json = r.toJson()
        assertEquals(r, MeshCopyV2.Record.fromJson(json))
        assertFalse(json.contains("127.0.0.1"))
        assertEquals(MeshCopyV2.Record(), MeshCopyV2.Record.fromJson("not json"))
    }

    // ---- Can't reach the other device: retried every ~15 s, then a failed state with Try again ----

    private val unreachable = "COPY stage=failed part=notes bytes=10/100 items=0/1 source=mesh error=unreachable"

    @Test
    fun `a start nobody answered is signed again at the next try`() = runTest {
        val s = starter()
        s.start(peer, link, "Studio Mac")
        s.onLogLine(unreachable)
        advanceTimeBy(15_000); runCurrent()
        assertEquals(listOf("c2lnbmVk", "c2lnbmVk"), engine.starts.map { it.third })
        assertEquals(2, signed.size)
    }

    @Test
    fun `after a restart one missed probe is tried again`() = runTest {
        store.r = MeshCopyV2.Record(MeshCopyV2.Record.Pending(peer, "Studio Mac", freshStart = false))
        linkFor = { null }
        val s = starter()
        s.reconnectNow()
        assertEquals(MeshCopyV2.Retry.After(15), s.unreachable.value)
        linkFor = { link }
        advanceTimeBy(15_000); runCurrent()
        assertEquals(1, engine.starts.size)
    }

    @Test
    fun `a copy that gave up is still tried by the 15-minute check, once each time`() = runTest {
        store.r = MeshCopyV2.Record(MeshCopyV2.Record.Pending(peer, "Studio Mac", freshStart = true), unreachableSince = now - 3600)
        val s = starter()
        s.checkNow()
        assertEquals(1, engine.starts.size)
        s.onLogLine(unreachable)
        assertEquals(MeshCopyV2.Retry.GaveUp, s.unreachable.value)
        s.checkNow()
        assertEquals("not again at once", 1, engine.starts.size)
        now += MeshCopyV2.SYNC_EVERY_S
        s.checkNow()
        assertEquals(2, engine.starts.size)
        s.onLogLine(done)
    }

    @Test
    fun `a refused token starts over by itself, signed, a few spaced times`() = runTest {
        val s = starter()
        s.start(peer, link, "Studio Mac")
        val refused = "COPY stage=failed part=- bytes=0/0 items=0/0 source=mesh error=token_refused"
        s.onLogLine(answered); s.onLogLine(refused)
        for ((i, wait) in MeshCopyRetry.WAITS_S.withIndex()) {
            advanceTimeBy(wait * 1000 - 1); runCurrent()
            assertEquals("not before $wait s", i + 1, engine.starts.size)
            advanceTimeBy(1); runCurrent()
            assertEquals(i + 2, engine.starts.size)
            assertEquals("c2lnbmVk", engine.starts.last().third)
            s.onLogLine(answered); s.onLogLine(refused)
        }
        advanceTimeBy(3_600_000); runCurrent()
        assertEquals("then only the 15-minute check", MeshCopyRetry.WAITS_S.size + 1, engine.starts.size)
    }

    @Test
    fun `a catch-up cut by closing the app is due at once after a restart`() = runTest {
        store.r = MeshCopyV2.Record(copied = mapOf(peer to now - MeshCopyV2.SYNC_EVERY_S))
        starter().reconnectNow()
        assertEquals(setOf(peer), store.r.cut)
        store.r = MeshCopyV2.Record.fromJson(store.r.copy(copied = mapOf(peer to now - 5)).toJson())
        val again = starter()
        again.reconnectNow()
        assertEquals(2, engine.syncs.size)
        again.onLogLine(done)
        assertTrue(store.r.cut.isEmpty())
        again.reconnectNow()
        assertEquals("a finished one waits its 15 minutes", 2, engine.syncs.size)
    }

    @Test
    fun `a catch-up that lost its link carries on by itself`() = runTest {
        store.r = MeshCopyV2.Record(copied = mapOf(peer to 0L))
        val s = starter()
        s.reconnectNow()
        s.onLogLine(unreachable)
        advanceTimeBy(15_000); runCurrent()
        assertEquals(2, engine.syncs.size)
        s.onLogLine(done)
    }

    @Test
    fun `a due device with no link right after a start is tried again, a few spaced times`() = runTest {
        store.r = MeshCopyV2.Record(copied = mapOf(peer to 0L))
        var dials = 0
        linkFor = { dials++; null }
        val s = starter()
        s.reconnectNow()
        advanceTimeBy(3_600_000); runCurrent()
        assertEquals("the first and the spaced ones, no loop", 1 + MeshCopyRetry.WAITS_S.size, dials)
        s.reconnectNow()
        linkFor = { link }
        advanceTimeBy(15_000); runCurrent()
        assertEquals(1, engine.syncs.size)
        s.onLogLine(done)
    }

    @Test
    fun `on screen a device syncs every 15 minutes, off screen hourly, and a removed one never`() = runTest {
        val start = now
        for ((on, mine, want) in listOf(Triple(true, true, 4), Triple(false, true, 1), Triple(true, false, 0))) {
            screen = on
            pairedNow = mine
            engine.syncs.clear()
            store.r = MeshCopyV2.Record(copied = mapOf(peer to start + testScheduler.currentTime / 1000))
            val job = kotlinx.coroutines.Job()
            val s = starter(kotlinx.coroutines.CoroutineScope(StandardTestDispatcher(testScheduler) + job)) { start + testScheduler.currentTime / 1000 }
            s.startTimedCheck()
            repeat(65) {
                advanceTimeBy(60_000); runCurrent()
                if (s.sync.value.running != null) s.onLogLine(done)
            }
            assertEquals("on screen $on, paired $mine", want, engine.syncs.size)
            job.cancel()
        }
    }

    @Test
    fun `one device that is away does not hold up the next`() = runTest {
        val away = "npub1" + "0".repeat(58)
        store.r = MeshCopyV2.Record(copied = mapOf(away to 0L, peer to 0L))
        linkForPeer = { if (it == away) null else link }
        starter().reconnectNow()
        assertEquals(listOf(peer), engine.syncs.map { it.first })
    }

    @Test
    fun `an unreachable copy is tried again in 15 s with the engine's token`() = runTest {
        val s = starter()
        s.start(peer, link, "Studio Mac")
        s.onLogLine(answered)
        s.onLogLine(unreachable)
        assertEquals(MeshCopyV2.Retry.After(15), s.unreachable.value)
        advanceTimeBy(14_000); runCurrent()
        assertEquals("not before 15 s", 1, engine.starts.size)
        advanceTimeBy(1_000); runCurrent()
        assertEquals(2, engine.starts.size)
        assertEquals("", engine.starts.last().third)
        assertEquals(1, signed.size)
    }

    @Test
    fun `after a few minutes of misses it fails, and Try again starts over`() = runTest {
        val s = starter()
        s.start(peer, link, "Studio Mac")
        s.onLogLine(unreachable)
        var tries = 1
        while (s.unreachable.value is MeshCopyV2.Retry.After) {
            now += 35 // the engine's ~20 s plus the 15 s wait
            advanceTimeBy(15_000); runCurrent()
            tries = engine.starts.size
            s.onLogLine(unreachable)
        }
        assertEquals(MeshCopyV2.Retry.GaveUp, s.unreachable.value)
        assertTrue("kept trying for the window: $tries", tries >= (MeshCopyV2.UNREACHABLE_RETRY_FOR_S / 35).toInt())
        advanceTimeBy(60_000); runCurrent()
        assertEquals("no tries after it failed", tries, engine.starts.size)
        assertEquals("still there to resume", peer, store.r.pending?.peer)

        s.tryAgain(); runCurrent()
        assertEquals(tries + 1, engine.starts.size)
        assertEquals(MeshCopyV2.Retry.None, s.unreachable.value)
        s.onLogLine(unreachable)
        assertEquals("a fresh window", MeshCopyV2.Retry.After(15), s.unreachable.value)
        s.onLogLine("COPY stage=done part=- bytes=0/0 items=5/5 source=mesh")
    }

    @Test
    fun `a copy moving again stops the retries`() = runTest {
        val s = starter()
        s.start(peer, link, "Studio Mac")
        s.onLogLine(unreachable)
        s.onLogLine("COPY stage=fetching part=notes bytes=20/100 items=0/1 source=mesh")
        assertEquals(MeshCopyV2.Retry.None, s.unreachable.value)
        assertNull(store.r.unreachableSince)
        advanceTimeBy(60_000); runCurrent()
        assertEquals(1, engine.starts.size)
    }

    @Test
    fun `a retry with no link to the device counts as a miss, then fails`() = runTest {
        val s = starter()
        s.start(peer, link, "Studio Mac")
        linkFor = { now += 60; null }
        s.onLogLine(unreachable)
        advanceTimeBy(10 * 15_000); runCurrent()
        assertEquals(MeshCopyV2.Retry.GaveUp, s.unreachable.value)
        assertEquals(1, engine.starts.size)
    }

    @Test
    fun `the retry window survives a restart`() {
        val r = MeshCopyV2.Record(MeshCopyV2.Record.Pending(peer, "Studio Mac", false), unreachableSince = 42L)
        assertEquals(r, MeshCopyV2.Record.fromJson(r.toJson()))
        assertNull(MeshCopyV2.Record.fromJson("""{"pending":null,"copied":{}}""").unreachableSince)
    }
}
