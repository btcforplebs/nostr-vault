package com.nostrvault.data.model.groups

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The join screen's member warning (Logen 2026-12-08). Apple twin: GroupMemberWebCheckTests.swift. */
class GroupMemberWebCheckTest {
    private fun key(c: Char) = c.toString().repeat(64)
    private val me = key('a')
    private val friend = key('b')
    private val stranger = key('c')
    private val stranger2 = key('d')
    private val blocked = key('e')
    private val blocked2 = key('f')
    private val trusted = setOf(friend)
    private val blockedSet = setOf(blocked, blocked2)
    private val own = setOf(me)

    @Test fun countsOutsideAndBlockedSkippingMeAndFriends() {
        val c = GroupMemberWebCheck.counts(listOf(me, friend, stranger, stranger2, blocked, blocked2), trusted, blockedSet, own)
        assertEquals(GroupMemberWebCheck.Counts(outside = 2, blocked = 2), c)
        assertEquals("2 members are outside your web · 2 people you blocked or muted are here", GroupMemberWebCheck.line(c!!))
    }

    @Test fun uppercaseAndDuplicateMembersCountOnce() {
        val c = GroupMemberWebCheck.counts(listOf(stranger, stranger.uppercase(), me.uppercase()), trusted, blockedSet, own)
        assertEquals(GroupMemberWebCheck.Counts(1, 0), c)
        assertEquals("1 member is outside your web", GroupMemberWebCheck.line(c!!))
    }

    @Test fun blockedBeatsTrusted() {
        val c = GroupMemberWebCheck.counts(listOf(blocked), trusted + blocked, blockedSet, own)!!
        assertEquals("1 person you blocked or muted is here", GroupMemberWebCheck.line(c))
    }

    @Test fun blockedBeatsOwn() {
        // A blocked person in the own set (e.g. a whitelisted npub) still counts as blocked.
        val c = GroupMemberWebCheck.counts(listOf(blocked), trusted, blockedSet, own + blocked)
        assertEquals(GroupMemberWebCheck.Counts(outside = 0, blocked = 1), c)
    }

    @Test fun allInsideHasNoWarning() {
        val c = GroupMemberWebCheck.counts(listOf(me, friend), trusted, blockedSet, own)!!
        assertTrue(c.isClear)
        assertNull(GroupMemberWebCheck.line(c))
    }

    @Test fun webNotLoadedFailsClosed() {
        assertEquals(GroupMemberWebCheck.Counts(1, 0), GroupMemberWebCheck.counts(listOf(me, friend), emptySet(), emptySet(), own))
    }

    @Test fun hiddenMemberListIsNullNotClear() {
        assertNull(GroupMemberWebCheck.counts(null, trusted, blockedSet, own))
    }
}
