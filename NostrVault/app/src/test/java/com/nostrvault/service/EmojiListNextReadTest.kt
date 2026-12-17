package com.nostrvault.service

import com.nostrvault.service.EmojiListRepository.Companion.nextRead
import com.nostrvault.service.EmojiListRepository.NextRead
import org.junit.Assert.assertEquals
import org.junit.Test

class EmojiListNextReadTest {
    private val old = "a".repeat(64)
    private val new = "b".repeat(64)

    @Test
    fun aSwitchReplacesTheOldAccountsRead() {
        assertEquals(NextRead.REPLACE, nextRead(old, new, force = false, due = true))
        assertEquals(NextRead.REPLACE, nextRead(old, new, force = true, due = true))
        // Even inside the minute: the new account has no list on screen.
        assertEquals(NextRead.REPLACE, nextRead(old, new, force = false, due = false))
    }

    @Test
    fun aForcedReadReplacesTheSameAccountsRead() {
        assertEquals(NextRead.REPLACE, nextRead(old, old, force = true, due = true))
    }

    @Test
    fun anUnforcedReadLetsTheOneInFlightFinish() {
        assertEquals(NextRead.SKIP, nextRead(old, old, force = false, due = true))
    }

    @Test
    fun noReadInFlight() {
        assertEquals(NextRead.START, nextRead(null, old, force = false, due = true))
        assertEquals(NextRead.START, nextRead(null, old, force = true, due = false))
        assertEquals(NextRead.SKIP, nextRead(null, old, force = false, due = false))
    }
}
