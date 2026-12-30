package com.nostrvault.vaultguide

import android.content.Context
import androidx.compose.ui.unit.dp
import com.nostrvault.data.model.FeedMode
import com.nostrvault.service.FeedService
import com.nostrvault.service.InterestListService
import com.nostrvault.tutorials.TutorialCenter
import com.nostrvault.tutorials.TutorialID
import com.nostrvault.tutorials.TutorialStatus
import com.nostrvault.tutorials.TutorialStore
import com.nostrvault.tutorials.next
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.launch

/**
 * Applies [FillYourVaultRule] to the active account's follow list: starts the
 * guide for a new account, marks it done without showing it for an account
 * that already follows 5, and finishes it when the feed fills. Also keeps
 * the web of trust (5 follows) once built, and moves the "Fill your feed" guide between its
 * screens ([phase]). `FillYourFeedOverlay` draws what this publishes.
 * iOS: FillYourVaultCoordinator.swift.
 *
 * [init] at app start (preferences only), [start] once FeedService exists.
 */
object FillYourVaultCoordinator {
    private var masterStore: VaultMasterStore? = null
    private var meterStore: FeedMeterStore? = null
    private var gateStore: FillYourFeedGateStore? = null
    private var started = false
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    /** Count the last time the rule ran, per account; null before the list is known. */
    private var lastCount: Pair<String, Int>? = null
    private var feed: FeedService? = null
    private var interests: InterestListService? = null
    private var account = ""
    /** The account whose meter state is loaded; null before the first. */
    private var loadedAccount: String? = null
    /** What the rule last ran on, to run it again after "Show All Again". */
    private var lastInputs: Triple<List<String>, Boolean, String>? = null

    private val _meter = MutableStateFlow(VaultMeter.of(emptyList(), "", false))
    /** The meter for the active account. The guide's views read it. */
    val meter: StateFlow<VaultMeter> = _meter.asStateFlow()

    private val _celebrateVaultMaster = MutableStateFlow(false)
    /** Set when this account first builds its web of trust; the meter plays
     *  the bolt once, then shows the "built" card ([showReadyCard]). */
    val celebrateVaultMaster: StateFlow<Boolean> = _celebrateVaultMaster.asStateFlow()

    private val _phase = MutableStateFlow(FillYourFeedPhase.OFF)
    /** Which of the guide's screens is up. */
    val phase: StateFlow<FillYourFeedPhase> = _phase.asStateFlow()

    private val _meterOn = MutableStateFlow(false)
    /** Whether the meter is on for this account (see [FeedMeterStore]). */
    val meterOn: StateFlow<Boolean> = _meterOn.asStateFlow()

    private val _locked = MutableStateFlow(false)
    /**
     * A new account short of 5 follows ([FillYourFeedGate]): no Skip, "Not
     * now" or "Hide the meter", and [closeGuide] does nothing.
     */
    val locked: StateFlow<Boolean> = _locked.asStateFlow()

    /** The meter folded down to its pill. */
    val meterCollapsed = MutableStateFlow(false)

    /**
     * The open meter's measured height. Post rises by it and the feed
     * scrolls clear of it (Tory: Post keeps priority); zero when folded.
     */
    val meterHeight = MutableStateFlow(0.dp)

    /** The person whose small profile card is open. */
    val profileCardPubkey = MutableStateFlow<String?>(null)

    /** True while the meter is drawn. */
    val meterShowing: Boolean get() = FillYourFeedGuide.showsMeter(_phase.value, _meterOn.value)

    fun init(context: Context) {
        if (masterStore != null) return
        val prefs = context.getSharedPreferences("vault_guide", Context.MODE_PRIVATE)
        val store = object : TutorialStore {
            override fun getString(key: String): String? = prefs.getString(key, null)
            override fun putString(key: String, value: String?) {
                prefs.edit().apply { if (value == null) remove(key) else putString(key, value) }.apply()
            }
        }
        masterStore = VaultMasterStore(store)
        meterStore = FeedMeterStore(store)
        gateStore = FillYourFeedGateStore(store)
    }

    /**
     * Setup made [account]'s key on this device: it can't finish the guide
     * before 5 follows. Never for an account someone signed in with.
     */
    fun requireFiveFollows(account: String) {
        gateStore?.require(account)
        if (account == this.account) refreshLock()
    }

    private fun refreshLock() {
        _locked.value = FillYourFeedGate.isLocked(gateStore?.isRequired(account) == true, _meter.value)
    }

    /** [activeAccount] is the same flow the tutorial cards and Feeds start key on. */
    fun start(feedService: FeedService, interestListService: InterestListService, activeAccount: Flow<String>) {
        if (started) return
        started = true
        feed = feedService
        interests = interestListService
        scope.launch {
            combine(
                feedService.followedPubkeys,
                feedService.followListIsKnown,
                activeAccount,
            ) { follows, known, account -> Triple(follows, known, account) }
                .collect { (follows, known, account) -> update(follows, known, account) }
        }
        // "Show All Again": the guide starts over with its first card, or is
        // done quietly past 5 so the page tutorials show again too.
        scope.launch {
            TutorialCenter.resets.drop(1).collect {
                meterStore?.set(false, account)
                _meterOn.value = false
                setCelebrate(false)
                setPhase(FillYourFeedPhase.OFF)
                lastInputs?.let { (follows, known, account) -> update(follows, known, account) }
            }
        }
        // The engine starts the guide (or Settings replays it): open it. A
        // replay always opens at the first card, even mid-guide.
        scope.launch {
            TutorialCenter.run.collect { run ->
                if (run?.id == TutorialID.FILL_YOUR_VAULT) {
                    val entry = if (run.replay) FillYourFeedPhase.INTRO else FillYourFeedGuide.entryPhase(_meterOn.value)
                    setPhase(entry)
                    // Back mid-guide after a relaunch: their topic feed, where
                    // they were finding people (iOS: FeedService's no-follows path).
                    if (entry == FillYourFeedPhase.BROWSING && _meter.value.count < VaultMeter.GOAL &&
                        followedTopics().isNotEmpty()
                    ) {
                        feed?.switchMode(FeedMode.HASHTAGS)
                    }
                }
            }
        }
    }

    // ── Guide steps ───────────────────────────────────────────────

    /** Intro: "Let's fill it". */
    fun beginFilling() {
        meterStore?.set(true, account)
        _meterOn.value = true
        meterCollapsed.value = false
        // 5 follows before the # step (Logen 2026-11-26): someone who already
        // follows a few (the scan-join people step) finds the rest on Discover,
        // among their follows' follows. Only a key that follows no one picks
        // topics: the # feed is where it finds its first people.
        // Built once and back under 5: a replay, like one past 5.
        val built = _meter.value.stage == VaultMeter.Stage.MASTER
        val next = FillYourFeedGuide.afterIntro(if (built) VaultMeter.GOAL else _meter.value.count)
        if (next == FillYourFeedPhase.BROWSING) feed?.switchMode(FeedMode.DISCOVERY)
        setPhase(next)
    }

    private val _savingTopics = MutableStateFlow(false)
    /** True while "Show posts" is saving the picked hashtags. */
    val savingTopics: StateFlow<Boolean> = _savingTopics.asStateFlow()

    private val _topicsError = MutableStateFlow<String?>(null)
    /**
     * Why the picked hashtags weren't saved, for the topics card to say. The
     * card stays up with the picks still ticked, so they can try again; it
     * used to open an empty topic feed while the chips quietly flipped back.
     */
    val topicsError: StateFlow<String?> = _topicsError.asStateFlow()

    fun clearTopicsError() { _topicsError.value = null }

    /** Topics: "Show posts". Follows the picked hashtags, then opens the topic feed behind the hint. */
    fun showPosts(topics: List<String>) {
        if (_savingTopics.value) return
        val service = interests
        val new = service?.let { s -> topics.filter { !s.isFollowing(it) } }.orEmpty()
        if (service == null || new.isEmpty()) return openTopicFeed()
        _savingTopics.value = true
        scope.launch {
            val saved = try { service.setFollowing(new, true) } finally { _savingTopics.value = false }
            if (saved) openTopicFeed() else _topicsError.value = service.failedText()
        }
    }

    private fun openTopicFeed() {
        _topicsError.value = null
        feed?.switchMode(FeedMode.HASHTAGS)
        setPhase(FillYourFeedPhase.HINT)
    }

    /** Hint: "Got it". On a replay past 5 it's the last button, so the guide closes. */
    fun dismissHint() {
        if (FillYourFeedGuide.hintEndsGuide(_meter.value)) closeGuide() else setPhase(FillYourFeedPhase.BROWSING)
    }

    /**
     * "Your web of trust is built": open Discover to find more people, put
     * the meter away and start the Feeds tutorial there. The picked topics
     * stay followed (Logen: keep them, don't ask). The tutorial waits for
     * Discover's first posts ([FirstPostsGate], started by the feed screen).
     */
    fun goToDiscover() {
        FirstPostsGate.hold(feed?.filteredNotes?.value.orEmpty().map { it.id })
        feed?.switchMode(FeedMode.DISCOVERY)
        closeGuide()
    }

    /** Discover drew its first posts after [goToDiscover]: the Feeds tutorial starts now. */
    fun startFeedsTutorial() {
        TutorialID.FILL_YOUR_VAULT.next?.let { TutorialCenter.replay(it) }
    }

    /** The bolt has crossed the meter: show the web-of-trust card. */
    fun showReadyCard() {
        setCelebrate(false)
        meterCollapsed.value = false
        setPhase(FillYourFeedPhase.READY)
    }

    /** Skip, "Not now", "Hide the meter" or the meter's close button: the guide closes and the meter goes away. */
    fun closeGuide() {
        // A new account under 5 has no way out (Logen 2026-11-27).
        if (_locked.value) return
        // Not active but not saved either: another tutorial was replayed over
        // it. Unsaved, it would start again at the next launch.
        if (TutorialCenter.isActive(TutorialID.FILL_YOUR_VAULT) ||
            TutorialCenter.status(TutorialID.FILL_YOUR_VAULT, account) == TutorialStatus.NOT_STARTED
        ) close(account)
        putMeterAway()
    }

    private fun putMeterAway() {
        meterStore?.set(false, account)
        _meterOn.value = false
        profileCardPubkey.value = null
        setCelebrate(false)
        setPhase(FillYourFeedPhase.OFF)
    }

    /** Closing the guide by hand: done past 5, skipped below. */
    fun close(account: String) {
        when (FillYourVaultRule.onClose(_meter.value.count)) {
            TutorialStatus.DONE -> TutorialCenter.finish(TutorialID.FILL_YOUR_VAULT, account)
            else -> TutorialCenter.skip(TutorialID.FILL_YOUR_VAULT, account)
        }
    }

    /** Hashtags this account already follows: they start picked. */
    fun followedTopics(): List<String> = interests?.hashtags?.value.orEmpty()

    /** "People your follows bring into your web of trust". */
    suspend fun countExtendedNetwork(): Int = feed?.countExtendedNetwork() ?: 0

    // ── State ─────────────────────────────────────────────────────

    private fun loadMeterState(account: String) {
        // The guide up for another account isn't this one's: it goes, unsaved,
        // and starts again there.
        val run = TutorialCenter.run.value
        if (run?.id == TutorialID.FILL_YOUR_VAULT) {
            val owner = run.account ?: loadedAccount
            if (!owner.isNullOrEmpty() && owner != account) TutorialCenter.leave(TutorialID.FILL_YOUR_VAULT)
        }
        loadedAccount = account
        _meterOn.value = meterStore?.isOn(account) == true
        meterCollapsed.value = false
        profileCardPubkey.value = null
        setCelebrate(false)
        if (!TutorialCenter.isActive(TutorialID.FILL_YOUR_VAULT)) setPhase(FillYourFeedPhase.OFF)
    }

    /** The guide is over but its meter is still on (see [FillYourFeedGuide.meterIsLeftOver]): it goes. */
    private fun dropLeftOverMeter() {
        // The bolt and the "built" card come first; the card's button ends it.
        if (_celebrateVaultMaster.value || _phase.value == FillYourFeedPhase.READY) return
        val id = TutorialID.FILL_YOUR_VAULT
        if (FillYourFeedGuide.meterIsLeftOver(
                _meterOn.value, TutorialCenter.isActive(id), TutorialCenter.status(id, account),
                masterStore?.isEarned(account) == true,
            )
        ) putMeterAway()
    }

    private fun setPhase(phase: FillYourFeedPhase) {
        _phase.value = phase
        holdOtherTutorials()
    }

    private fun setCelebrate(on: Boolean) {
        _celebrateVaultMaster.value = on
        holdOtherTutorials()
    }

    /** Fill your vault is done once 5 are followed, but its bolt and
     *  "built" card are still up: no page tutorial may start over them. */
    private fun holdOtherTutorials() {
        TutorialCenter.held = _celebrateVaultMaster.value || _phase.value == FillYourFeedPhase.READY
    }

    private fun update(follows: List<String>, listKnown: Boolean, account: String) {
        this.account = account
        lastInputs = Triple(follows, listKnown, account)
        if (account != loadedAccount) loadMeterState(account)
        val store = masterStore
        var meter = VaultMeter.of(follows, account, store?.isEarned(account) == true)
        val known = listKnown && account.isNotEmpty()
        val previous = lastCount?.takeIf { it.first == account }?.second
        if (known) lastCount = account to meter.count

        if (known && store?.record(meter, account) == true) {
            meter = VaultMeter.of(follows, account, true)
            // Only the guide's people get the bolt.
            if (_meterOn.value) setCelebrate(true)
        }
        _meter.value = meter
        refreshLock()

        val id = TutorialID.FILL_YOUR_VAULT
        when (FillYourVaultRule.onFollowsChanged(
            listKnown = known,
            previousCount = previous,
            count = meter.count,
            status = TutorialCenter.status(id, account),
            isActive = TutorialCenter.isActive(id),
        )) {
            FillYourVaultRule.Action.NONE -> Unit
            FillYourVaultRule.Action.START -> TutorialCenter.startIfEligible(id, account)
            FillYourVaultRule.Action.FINISH_SILENTLY -> TutorialCenter.finishQuietly(id, account)
            FillYourVaultRule.Action.FINISH -> {
                TutorialCenter.finish(id, account)
                profileCardPubkey.value = null
                // With the meter up, the bolt plays first and opens the card.
                if (!_celebrateVaultMaster.value) setPhase(FillYourFeedPhase.READY)
            }
        }
        dropLeftOverMeter()
    }
}
