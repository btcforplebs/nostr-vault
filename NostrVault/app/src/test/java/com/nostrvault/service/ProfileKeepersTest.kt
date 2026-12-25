package com.nostrvault.service

import com.nostrvault.data.model.FeedProfile
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** People you follow or chat with are never trimmed from the profile cache (search audit finding 6). */
class ProfileKeepersTest {
    @Test fun followsAndChatPartnersOutliveAnyNumberOfNewerStrangers() {
        val keepers = ProfileKeepers()
        val follows = (1..3_000).map { "follow$it" }
        keepers.keep(follows)
        keepers.keep(listOf("chat"))
        // Another account's follows, after a switch: the first account's stay.
        keepers.keep(listOf("other"))
        val old = (follows + "chat" + "other").associateWith { FeedProfile(pubkey = it, name = it, fetchedAt = 1) }
        val strangers = (1..9_000).associate { "s$it" to FeedProfile(pubkey = "s$it", fetchedAt = 1_000L + it) }
        val kept = trimProfileMap(old + strangers, keep = 4_000, always = keepers.all())
        assertTrue(kept.keys.containsAll(old.keys))
        assertEquals(old.size + 4_000, kept.size)
    }

    @Test fun nothingIsTrimmedUntilFollowsHadTimeToLoad() {
        var now = 1_000L
        val keepers = ProfileKeepers { now }
        assertFalse(keepers.settled)
        now += ProfileKeepers.SETTLE_MS
        assertTrue(keepers.settled)
        // Both sources report to it, and the trim asks it.
        val main = File("src/main/java/com/nostrvault/service")
        assertTrue("profileKeepers.keep(list)" in File(main, "FeedService.kt").readText())
        assertTrue("profileKeepers.keep(ids" in File(main, "DMService.kt").readText())
        assertTrue("switcherAccountHexes() + profileKeepers.all()" in File(main, "nostr/NostrServiceProfiles.kt").readText())
    }
}
