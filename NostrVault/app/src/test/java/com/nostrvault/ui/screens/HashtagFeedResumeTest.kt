package com.nostrvault.ui.screens

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** NU2: the topic feed jumped to the top after a follow (its posts were wiped and reloaded). */
class HashtagFeedResumeTest {
    private fun resumes(
        oldFollows: Set<String> = setOf("a", "b"),
        newFollows: Set<String> = setOf("a", "b"),
        oldTrust: Set<String>? = setOf("a", "b", "w1"),
        newTrust: Set<String>? = setOf("a", "b", "w1"),
        switchingScreen: Boolean = false,
        sameTags: Boolean = true,
        hasPosts: Boolean = true,
        screenedOpen: Boolean = false,
    ) = HashtagFeedResume.resumes(
        switchingScreen, sameTags, hasPosts, screenedOpen, oldFollows, newFollows, oldTrust, newTrust,
    )

    @Test
    fun aFollowUnderTheWebOfTrustKeepsThePosts() {
        assertTrue(resumes(
            newFollows = setOf("a", "b", "c"),
            newTrust = setOf("a", "b", "c", "w1", "w2"),
        ))
    }

    @Test
    fun aFollowWhileTheTrustSetIsUnchangedKeepsThePosts() {
        assertTrue(resumes(newFollows = setOf("a", "b", "c")))
    }

    @Test
    fun aFollowWithTheShieldOffKeepsThePosts() {
        assertTrue(resumes(newFollows = setOf("a", "b", "c"), oldTrust = null, newTrust = null))
    }

    @Test
    fun nothingChangedKeepsThePosts() {
        assertTrue(resumes())
    }

    @Test
    fun anUnfollowReloads() {
        assertFalse(resumes(newFollows = setOf("a")))
    }

    @Test
    fun aShrunkenWebReloads() {
        assertFalse(resumes(newTrust = setOf("a", "b")))
    }

    @Test
    fun aShieldChangeReloads() {
        assertFalse(resumes(newTrust = null))
        assertFalse(resumes(oldTrust = null))
    }

    @Test
    fun otherTagsOrAScreeningSwitchOrNoPostsReload() {
        assertFalse(resumes(sameTags = false))
        assertFalse(resumes(switchingScreen = true))
        assertFalse(resumes(hasPosts = false))
    }

    @Test
    fun screenedFollowsNeverReload() {
        assertTrue(resumes(newFollows = setOf("a"), oldTrust = null, newTrust = null, screenedOpen = true))
    }
}
