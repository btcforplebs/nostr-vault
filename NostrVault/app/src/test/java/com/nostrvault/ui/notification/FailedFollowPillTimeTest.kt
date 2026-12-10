package com.nostrvault.ui.notification

import org.junit.Assert.assertEquals
import org.junit.Test

/** A failed follow stays up long enough to read: 5-20 s by length, like iOS FollowPill (#3448). */
class FailedFollowPillTimeTest {

    private fun failed(reason: String) = FollowNotification(recipientName = "Alice", kind = FollowKind.FAILED(reason))

    @Test fun aShortReasonGetsFiveSeconds() {
        assertEquals(5_000L, failed("Couldn't follow.").autoDismissMs)
    }

    @Test fun aLongReasonGetsMoreTime() {
        val reason = "Couldn't follow. Your own relays aren't known: add a relay list in Settings > Relays, then try again."
        assertEquals((reason.length / 12.0 * 1_000).toLong(), failed(reason).autoDismissMs)
        assert(failed(reason).autoDismissMs > 5_000L)
    }

    @Test fun aVeryLongReasonStopsAtTwentySeconds() {
        assertEquals(20_000L, failed("x".repeat(1_000)).autoDismissMs)
    }

    @Test fun successPillsKeepTheirTimes() {
        assertEquals(3_000L, FollowNotification(recipientName = "A", kind = FollowKind.FOLLOWED).autoDismissMs)
        assertEquals(5_000L, FollowNotification(recipientName = "A", kind = FollowKind.FOLLOWED, undo = {}).autoDismissMs)
    }
}
