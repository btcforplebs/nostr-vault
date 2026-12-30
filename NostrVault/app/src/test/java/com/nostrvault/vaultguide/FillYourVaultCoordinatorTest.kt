package com.nostrvault.vaultguide

import android.content.Context
import android.content.SharedPreferences
import com.nostrvault.data.model.FeedNote
import com.nostrvault.service.FeedService
import com.nostrvault.service.InterestListService
import com.nostrvault.tutorials.TutorialCenter
import com.nostrvault.tutorials.TutorialID
import com.nostrvault.tutorials.TutorialStatus
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.AfterClass
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.BeforeClass
import org.junit.Test

/**
 * The guide always ends: its bar and pill go for good (Logen 2026-12-30, a
 * gold "Web of trust" bar that stayed over the feed). Leaving an account and
 * coming back loads its saved state, the same as a restart.
 */
class FillYourVaultCoordinatorTest {
    companion object {
        private val follows = MutableStateFlow<List<String>>(emptyList())
        private val known = MutableStateFlow(true)
        private val account = MutableStateFlow("")
        private var accounts = 0

        private fun prefs(): SharedPreferences {
            val map = HashMap<String, String>()
            val editor = mockk<SharedPreferences.Editor>()
            every { editor.putString(any(), any()) } answers { map[firstArg()] = secondArg(); editor }
            every { editor.remove(any()) } answers { map.remove(firstArg<String>()); editor }
            every { editor.apply() } returns Unit
            return mockk {
                every { getString(any(), any()) } answers { map[firstArg()] }
                every { edit() } returns editor
            }
        }

        @OptIn(ExperimentalCoroutinesApi::class)
        @BeforeClass @JvmStatic fun start() {
            Dispatchers.setMain(UnconfinedTestDispatcher())
            val files = HashMap<String, SharedPreferences>()
            val context = mockk<Context> {
                every { getSharedPreferences(any(), any()) } answers { files.getOrPut(firstArg()) { prefs() } }
            }
            val feed = mockk<FeedService>(relaxed = true) {
                every { followedPubkeys } returns follows
                every { followListIsKnown } returns known
                every { filteredNotes } returns MutableStateFlow(emptyList<FeedNote>())
            }
            val interests = mockk<InterestListService>(relaxed = true) {
                every { isFollowing(any()) } returns true
                every { hashtags } returns MutableStateFlow(emptyList())
            }
            TutorialCenter.init(context)
            FillYourVaultCoordinator.init(context)
            FillYourVaultCoordinator.start(feed, interests, account)
        }

        @OptIn(ExperimentalCoroutinesApi::class)
        @AfterClass @JvmStatic fun stop() {
            TutorialCenter.resetAll("")
            Dispatchers.resetMain()
        }
    }

    private val guide = FillYourVaultCoordinator
    private val id = TutorialID.FILL_YOUR_VAULT
    private lateinit var me: String

    private fun follow(n: Int) { follows.value = (0 until n).map { "p$it" } }
    private fun status(id: TutorialID = this.id) = TutorialCenter.status(id, me)

    /** Someone else's empty screen, then back with [n] follows. */
    private fun comeBack(n: Int) {
        known.value = false
        account.value = ""
        follow(n)
        account.value = me
        known.value = true
    }

    private fun open(n: Int) {
        me = "account${accounts++}"
        comeBack(n)
    }

    /** From the first card to the feed with the meter. */
    private fun walkToHint() {
        assertEquals(FillYourFeedPhase.INTRO, guide.phase.value)
        guide.beginFilling()
        assertEquals(FillYourFeedPhase.TOPICS, guide.phase.value)
        guide.showPosts(listOf("nostr"))
        assertEquals(FillYourFeedPhase.HINT, guide.phase.value)
        assertTrue(guide.meterShowing)
    }

    private fun assertGone() {
        assertFalse(guide.meterShowing)
        assertFalse(guide.meterOn.value)
        assertEquals(FillYourFeedPhase.OFF, guide.phase.value)
        assertFalse(TutorialCenter.isActive(id))
        assertFalse(TutorialCenter.held)
    }

    @Before fun clean() {
        known.value = false
        account.value = ""
        TutorialCenter.active.value?.let { TutorialCenter.leave(it) }
    }

    @Test fun finishingTakesTheMeterAwayForGood() {
        open(0)
        walkToHint()
        guide.dismissHint()
        assertEquals(FillYourFeedPhase.BROWSING, guide.phase.value)
        follow(5)
        assertTrue(guide.celebrateVaultMaster.value)
        guide.showReadyCard()
        assertEquals(FillYourFeedPhase.READY, guide.phase.value)
        guide.goToDiscover()
        assertGone()
        comeBack(5)
        assertGone()
        follow(6)
        assertGone()
        assertEquals(TutorialStatus.DONE, status())
    }

    /** The app closed between the 5th follow and the "built" card. */
    @Test fun aMeterLeftOnAtFiveGoesAtTheNextLaunch() {
        open(0)
        walkToHint()
        guide.dismissHint()
        follow(5)
        assertTrue(guide.meterOn.value)
        comeBack(5)
        assertGone()
        // Unfollowing back under 5 doesn't bring it back either.
        comeBack(3)
        assertGone()
    }

    @Test fun aNewAccountStaysHeldUnderFive() {
        open(0)
        guide.requireFiveFollows(me)
        assertTrue(guide.locked.value)
        walkToHint()
        guide.dismissHint()
        follow(3)
        guide.closeGuide()
        assertTrue(guide.meterShowing)
        comeBack(4)
        assertEquals(FillYourFeedPhase.BROWSING, guide.phase.value)
        assertTrue(guide.meterShowing)
        assertTrue(guide.locked.value)
        follow(5)
        assertFalse(guide.locked.value)
        guide.closeGuide()
        assertGone()
    }

    @Test fun aReplayPastFiveEndsWithItsLastButton() {
        open(7)
        assertGone()
        assertEquals(TutorialStatus.DONE, status())
        repeat(2) {
            TutorialCenter.replay(id)
            walkToHint()
            guide.dismissHint()
            assertGone()
        }
        assertEquals(TutorialStatus.DONE, status())
    }

    @Test fun aReplayPastFiveLeftHalfWayIsGoneAtTheNextLaunch() {
        open(7)
        TutorialCenter.replay(id)
        walkToHint()
        comeBack(7)
        assertGone()
    }

    @Test fun skipStaysClosed() {
        open(2)
        assertEquals(FillYourFeedPhase.INTRO, guide.phase.value)
        guide.closeGuide()
        assertGone()
        comeBack(2)
        assertGone()
        assertEquals(TutorialStatus.SKIPPED, status())
    }

    /** Settings replayed another tutorial over the guide's first card. */
    @Test fun skipStaysClosedWithAnotherTutorialUp() {
        open(2)
        TutorialCenter.replay(TutorialID.FEEDS)
        guide.closeGuide()
        assertTrue(TutorialCenter.isActive(TutorialID.FEEDS))
        TutorialCenter.skip(TutorialID.FEEDS, me)
        comeBack(2)
        assertGone()
    }

    @Test fun replayMidGuideOpensTheFirstCard() {
        open(2)
        guide.beginFilling()
        assertEquals(FillYourFeedPhase.BROWSING, guide.phase.value)
        TutorialCenter.replay(id)
        assertEquals(FillYourFeedPhase.INTRO, guide.phase.value)
    }

    @Test fun theGuideDoesNotFollowYouToAnotherAccount() {
        open(0)
        val first = me
        open(9)
        assertGone()
        assertNull(TutorialCenter.active.value)
        me = first
        assertEquals(TutorialStatus.NOT_STARTED, status())
        comeBack(0)
        assertEquals(FillYourFeedPhase.INTRO, guide.phase.value)
    }

    @Test fun showAllAgainStartsOverWithoutARestart() {
        open(8)
        TutorialCenter.resetAll(me)
        assertGone()
        assertEquals(TutorialStatus.DONE, status())
        TutorialCenter.startIfEligible(TutorialID.FEEDS, me)
        assertTrue(TutorialCenter.isActive(TutorialID.FEEDS))
        TutorialCenter.leave(TutorialID.FEEDS)

        open(2)
        guide.beginFilling()
        TutorialCenter.resetAll(me)
        assertEquals(FillYourFeedPhase.INTRO, guide.phase.value)
        assertFalse(guide.meterShowing)
    }
}
