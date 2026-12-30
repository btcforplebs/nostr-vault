package com.nostrvault.vaultguide

import com.nostrvault.tutorials.TutorialStatus
import com.nostrvault.tutorials.TutorialStore

/**
 * The "Fill your feed" guide's screens and the rules for moving between
 * them. No UI here, so the flow is tested on its own; the overlay draws
 * whatever `phase` says. The tutorial ID stays `fill-your-vault` (it is the
 * storage key); people see "Fill your feed". iOS: FillYourFeedGuide.swift.
 */
enum class FillYourFeedPhase {
    /** Nothing from the guide on screen (the meter may still show). */
    OFF,
    /** "Fill your feed": you → your follows → their follows. */
    INTRO,
    /** "What are you into?": the topic chips. */
    TOPICS,
    /** "Find people you like": the small hint over the topic feed. */
    HINT,
    /** No card; the person is browsing with the meter. */
    BROWSING,
    /** "Your web of trust is built", shown once at 5 follows. Its button
     *  opens Discover and starts the Feeds tutorial. */
    READY,
}

object FillYourFeedGuide {
    /** The meter and pill at 5 (Logen: plain trust wording). */
    const val MASTER_TITLE = "Web of trust"

    /** The one-time card at 5. */
    const val READY_TITLE = "Your web of trust is built"
    /** The card's button: Discover, where the Feeds tutorial starts. */
    const val READY_BUTTON = "Next: Discover people"

    /**
     * Where the guide opens when the tutorial engine starts it. Someone who
     * already got past the intro (the meter is on) and relaunched mid-way
     * goes straight back to the feed.
     */
    fun entryPhase(meterOn: Boolean): FillYourFeedPhase =
        if (meterOn) FillYourFeedPhase.BROWSING else FillYourFeedPhase.INTRO

    /**
     * Where "Let's fill it" goes. 5 follows come before the # step on every
     * join path (Logen 2026-11-26): with 1 to 4 already followed (joined by
     * scan) it skips the topics and goes to the feed with the meter. Only a
     * key that follows no one, or one already past 5 (a replay), picks topics.
     */
    fun afterIntro(follows: Int): FillYourFeedPhase =
        if (follows in 1 until VaultMeter.GOAL) FillYourFeedPhase.BROWSING else FillYourFeedPhase.TOPICS

    /**
     * Whether the hint's "Got it" is the guide's last button: the web of
     * trust is built already (a replay), so no 5th follow is coming to end it.
     */
    fun hintEndsGuide(meter: VaultMeter): Boolean = meter.stage == VaultMeter.Stage.MASTER

    /**
     * A meter nothing would ever take away: the guide is over (done, or the
     * web of trust was built and the app closed before the "built" card) but
     * the meter is still on. Never under 5 for the first time.
     */
    fun meterIsLeftOver(meterOn: Boolean, guideActive: Boolean, status: TutorialStatus, earned: Boolean): Boolean =
        meterOn && !guideActive && (status == TutorialStatus.DONE || earned)

    /** At 5 the meter gets a plain close button instead of the fold arrow. */
    fun meterCloses(meter: VaultMeter): Boolean = meter.stage == VaultMeter.Stage.MASTER

    /**
     * Whether the meter is drawn. It is on from "Let's fill it" until it is
     * hidden, so an account the guide finished quietly never sees one.
     */
    fun showsMeter(phase: FillYourFeedPhase, meterOn: Boolean): Boolean =
        meterOn && phase != FillYourFeedPhase.INTRO && phase != FillYourFeedPhase.TOPICS

    /**
     * The ready card's "people your follows bring in". The tally stops at
     * [com.nostrvault.service.ContactManager.EXTENDED_NETWORK_CAP], so a count
     * at the cap reads "500+", never as an exact 500 (first-run report break 6).
     */
    fun reachText(count: Int, cap: Int = com.nostrvault.service.ContactManager.EXTENDED_NETWORK_CAP): String =
        if (count >= cap) "%,d+".format(cap) else "%,d".format(count)

    /** While the meter is up, tapping a person opens the small profile card. */
    fun opensProfileCard(meterShowing: Boolean): Boolean = meterShowing

    fun showPostsTitle(selected: Int): String =
        if (selected == 0) "Pick at least one" else "Show posts ($selected)"

    fun meterTitle(meter: VaultMeter, compact: Boolean): String = when {
        meter.stage == VaultMeter.Stage.MASTER -> MASTER_TITLE
        compact -> meter.compactProgressText
        else -> meter.progressText
    }

    /** Under 5 it says how many are left: "3 more to go" (same as iOS). */
    fun meterSubtitle(meter: VaultMeter): String = when (meter.stage) {
        VaultMeter.Stage.FILLING -> FillYourFeedGate.leftText(meter)
        VaultMeter.Stage.MASTER -> "${VaultMeter.GOAL} people followed"
    }

    /** The collapsed pill: "3/5", or the title once built. */
    fun pillText(meter: VaultMeter): String =
        if (meter.stage == VaultMeter.Stage.MASTER) MASTER_TITLE else meter.compactProgressText

    /** Fraction of the pill's ring: progress toward 5. */
    fun ringFraction(meter: VaultMeter): Float =
        if (meter.stage == VaultMeter.Stage.MASTER) 1f
        else minOf(meter.count, VaultMeter.GOAL).toFloat() / VaultMeter.GOAL
}

/**
 * Per account: whether the meter is on. Set on "Let's fill it", cleared by
 * its close button, "Hide the meter", Skip, "Not now" or the last card's
 * button, and at launch once the guide is over. Kept so a
 * relaunch mid-guide resumes on the feed with the meter.
 */
class FeedMeterStore(private val store: TutorialStore) {
    private fun key(account: String) = "fillYourFeed.meter.$account"

    fun isOn(account: String): Boolean = account.isNotEmpty() && store.getString(key(account)) == "on"

    fun set(on: Boolean, account: String) {
        if (account.isEmpty()) return
        store.putString(key(account), if (on) "on" else "off")
    }
}
