package com.nostrvault.vaultguide

import com.nostrvault.tutorials.TutorialCenter
import com.nostrvault.tutorials.TutorialID
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Before
import org.junit.Test

/** NU4: the Feeds tutorial and the notification question landed on an empty Discover at once. */
@OptIn(ExperimentalCoroutinesApi::class)
class FirstPostsGateTest {
    // The coordinator's scope runs on Main.
    @Before fun setUp() = Dispatchers.setMain(UnconfinedTestDispatcher())
    @After fun tearDown() {
        TutorialCenter.resetAll("")
        Dispatchers.resetMain()
    }

    @Test
    fun theFeedsTutorialWaitsForDiscoversFirstPosts() {
        FillYourVaultCoordinator.goToDiscover()
        assertNotEquals(TutorialID.FEEDS, TutorialCenter.active.value)
        assertTrue(FirstPostsGate.waiting.value)

        // Still empty, then another feed's posts: no start.
        assertFalse(FirstPostsGate.postsShown(inDiscover = true, noteIds = emptyList()))
        assertFalse(FirstPostsGate.postsShown(inDiscover = false, noteIds = listOf("x")))
        assertNotEquals(TutorialID.FEEDS, TutorialCenter.active.value)

        assertTrue(FirstPostsGate.postsShown(inDiscover = true, noteIds = listOf("d1")))
        FillYourVaultCoordinator.startFeedsTutorial()
        assertEquals(TutorialID.FEEDS, TutorialCenter.active.value)
        assertFalse(FirstPostsGate.waiting.value)
        // Once only.
        assertFalse(FirstPostsGate.postsShown(inDiscover = true, noteIds = listOf("d2")))
    }

    @Test
    fun postsAlreadyOnScreenDontCount() {
        assertFalse(FirstPostsGate.releases(true, true, listOf("old"), heldIds = setOf("old")))
        assertTrue(FirstPostsGate.releases(true, true, listOf("old", "new"), heldIds = setOf("old")))
        assertFalse(FirstPostsGate.releases(false, true, listOf("new"), heldIds = emptySet()))
    }

    @Test
    fun theNotificationQuestionWaitsForNothingElseUp() {
        val off = FillYourFeedPhase.OFF
        assertTrue(FirstPostsGate.notificationMayAsk(false, off, false, null))
        // Right after setup: the locked guide is up.
        assertFalse(FirstPostsGate.notificationMayAsk(true, off, false, null))
        assertFalse(FirstPostsGate.notificationMayAsk(false, FillYourFeedPhase.entries.first { it != off }, false, null))
        // Discover still empty, or the Feeds tutorial showing.
        assertFalse(FirstPostsGate.notificationMayAsk(false, off, true, null))
        assertFalse(FirstPostsGate.notificationMayAsk(false, off, false, TutorialID.FEEDS))
    }
}
