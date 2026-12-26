package com.nostrvault.service

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import kotlinx.coroutines.cancel
import org.junit.Test

/** Which profiles are on screen, so their kind 0 skips the 200 ms emit debounce. */
class OpenProfilesTest {
    @Test fun markFollowsTheScreen() {
        val open = OpenProfiles()
        val mark = open.Mark()
        mark.set("a")
        assertTrue("a" in open)
        mark.set("b")
        assertFalse("a" in open)
        assertTrue("b" in open)
        mark.clear()
        assertFalse("b" in open)
    }

    @Test fun twoScreensOnOnePersonBothHaveToClose() {
        val open = OpenProfiles()
        val first = open.Mark().apply { set("a") }
        val second = open.Mark().apply { set("a") }
        first.clear()
        assertTrue("a" in open)
        second.clear()
        assertFalse("a" in open)
    }
}

/** An open profile's kind 0 reaches the profile map at once; others wait for the 200 ms batch. */
class OpenProfileEmitTest {
    private val scope = kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.SupervisorJob() + kotlinx.coroutines.Dispatchers.Default)

    @org.junit.After fun tearDown() { scope.cancel() }

    private fun service(open: OpenProfiles): NostrService {
        val nostr = io.mockk.mockk<NostrService>(relaxed = true)
        io.mockk.every { nostr.pendingProfiles } returns HashMap()
        io.mockk.every { nostr.pendingProfileNotify } returns HashSet()
        io.mockk.every { nostr.profileEmitLock } returns java.util.concurrent.locks.ReentrantLock()
        io.mockk.every { nostr.openProfiles } returns open
        io.mockk.every { nostr._profiles } returns kotlinx.coroutines.flow.MutableStateFlow(emptyMap())
        io.mockk.every { nostr.profileRepository } returns com.nostrvault.data.local.ProfileRepository
        io.mockk.every { nostr.scope } returns scope
        // A save to disk counts as queued already, so none starts: on this mock it throws, and fails a later runTest test.
        io.mockk.every { nostr.profileSaveJob } returns kotlinx.coroutines.Job()
        io.mockk.every { nostr.lastProfileSaveTime } returns Long.MAX_VALUE
        io.mockk.every { nostr.pendingProfileUpdates } returns mutableSetOf()
        io.mockk.every { nostr.profileUpdateLock } returns java.util.concurrent.locks.ReentrantLock()
        io.mockk.every { nostr._profileUpdates } returns kotlinx.coroutines.flow.MutableSharedFlow()
        return nostr
    }

    private val pk = "d".repeat(64)

    @Test fun openProfileHeaderSkipsTheDebounce() {
        val open = OpenProfiles().apply { opened(pk) }
        val nostr = service(open)
        val start = System.nanoTime()
        nostr.parseAndCacheProfile(pk, """{"name":"Open"}""", 1L)
        while (nostr._profiles.value[pk] == null && System.nanoTime() - start < 2_000_000_000L) Thread.sleep(2)
        val ms = (System.nanoTime() - start) / 1_000_000
        assertTrue("shown after $ms ms", ms < NostrService.PROFILE_EMIT_DEBOUNCE_MS - 50)
    }

    @Test fun otherProfilesStillBatch() {
        val nostr = service(OpenProfiles())
        nostr.parseAndCacheProfile(pk, """{"name":"Listed"}""", 1L)
        Thread.sleep(NostrService.PROFILE_EMIT_DEBOUNCE_MS / 2)
        assertTrue(nostr._profiles.value[pk] == null)
        Thread.sleep(NostrService.PROFILE_EMIT_DEBOUNCE_MS * 3)
        assertTrue(nostr._profiles.value[pk]?.name == "Listed")
    }
}
