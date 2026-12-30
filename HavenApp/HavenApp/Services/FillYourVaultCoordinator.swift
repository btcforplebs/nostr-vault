import Foundation
import Combine
import CoreGraphics

/// Applies `FillYourVaultRule` to the active account's follow list: starts the
/// guide for a new account, marks it done without showing it for an account
/// that already follows 5, and finishes it when the feed fills. Also keeps
/// the web of trust (5 follows) once built, and moves the "Fill your feed" guide between its
/// screens (`phase`). `FillYourFeedOverlay` draws what this publishes.
@MainActor
final class FillYourVaultCoordinator: ObservableObject {
    static let shared = FillYourVaultCoordinator()

    /// The meter for the active account, rebuilt on every follow change.
    @Published private(set) var meter = VaultMeter(follows: [], owner: "", masterEarned: false)
    /// Set when this account builds its web of trust for the first time; the
    /// meter plays the gold bolt once, then shows the "built" card.
    @Published var celebrateVaultMaster = false {
        didSet { holdOtherTutorials() }
    }
    /// Which of the guide's screens is up.
    @Published private(set) var phase: FillYourFeedPhase = .off {
        didSet { holdOtherTutorials() }
    }
    /// Whether the meter is on for this account (see `FeedMeterStore`).
    @Published private(set) var meterOn = false
    /// The meter folded down to its pill.
    @Published var meterCollapsed = false
    /// The open meter's measured height. Post rises by it and the feed
    /// scrolls clear of it (Tory: Post keeps priority).
    @Published var meterHeight: CGFloat = 0
    /// The topic step's save is running.
    @Published private(set) var savingTopics = false
    /// Why the topic step's save failed; nil when it didn't.
    @Published private(set) var topicSaveError: String?
    /// The person whose small profile card is open.
    @Published var profileCardPubkey: String?
    /// This account was made by New to Nostr here and hasn't reached 5:
    /// the guide can't be skipped, dismissed or its meter hidden yet.
    @Published private(set) var required = false

    private let masterStore = VaultMasterStore()
    private let meterStore = FeedMeterStore(store: UserDefaultsTutorialStore())
    private let requiredStore = FeedGuideRequiredStore(store: UserDefaultsTutorialStore())
    private var cancellables = Set<AnyCancellable>()
    private var started = false
    /// Count the last time the rule ran, per account; nil before the list is known.
    private var lastCount: (account: String, count: Int)?
    private var wasActive = false
    private var seenRevision = 0
    /// Whose guide is on screen, and whose meter state is loaded; nil before.
    private var guideAccount: String?
    private var loadedAccount: String?
    /// Discover opened from the ready card, its tutorial waiting for posts.
    private var discoverHandoff = DiscoverHandoff()

    private init() {}

    private var account: String { ConfigService.shared.activeAccountHexPubkey }

    /// True while the meter is drawn.
    var meterShowing: Bool { FillYourFeedGuide.showsMeter(phase: phase, meterOn: meterOn) }

    /// Skip, "Not now" and "Hide the meter" are offered.
    var canLeave: Bool { FillYourFeedGuide.canLeave(required: required, count: meter.count) }

    /// The cards' Skip: closes the guide, or nil (no Skip) while it can't be left.
    var skipAction: (() -> Void)? {
        canLeave ? { [weak self] in self?.closeGuide() } : nil
    }

    /// New to Nostr setup made this key: hold the guide until 5 follows.
    func requireFive(account: String) {
        requiredStore.set(true, account: account)
        if account == self.account { required = true }
    }

    /// How far the open meter pushes Post up and the feed's end in. The
    /// collapsed pill shares Post's row on the leading edge, so it takes none.
    var meterLift: CGFloat {
        meterShowing && !meterCollapsed && meterHeight > 0 ? meterHeight + FloatingButtonRow.gap : 0
    }

    func start() {
        guard !started else { return }
        started = true
        let feed = FeedService.shared
        // @Published fires before the new value is stored, so hop to the next
        // main-queue turn and read the settled state from the services.
        Publishers.Merge4(
            feed.$followedPubkeys.map { _ in () },
            feed.$isLoadingContacts.map { _ in () },
            feed.$contactListConfirmed.map { _ in () },
            ConfigService.shared.$activeAccountHexPubkey.map { _ in () }
        )
        .merge(with: feed.$hasAttemptedContactLoad.map { _ in () })
        .receive(on: DispatchQueue.main)
        .sink { [weak self] in self?.update() }
        .store(in: &cancellables)

        // The engine starts the guide (or Settings replays it): open it.
        TutorialCenter.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.followEngine() }
            .store(in: &cancellables)

        // The rows the feed draws: Discover's first ones let its tutorial go.
        feed.$filteredNotes.map(\.count).removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] rows in self?.discoverRowsShown(rows) }
            .store(in: &cancellables)
    }

    // MARK: - Guide steps

    /// Intro: "Let's fill it". Someone already past 5 (a replay) has nothing
    /// to fill: they get the last card, never a meter that can't move.
    func beginFilling() {
        let next = FillYourFeedGuide.afterIntro(follows: followsSoFar)
        guard next != .ready else { phase = next; return }
        meterStore.set(true, account: account)
        meterOn = true
        meterCollapsed = false
        if next == .browsing { FeedService.shared.switchMode(.discovery) }
        phase = next
    }

    /// Followed, plus follows still waiting for the list to load (setup's
    /// referrer picks queue until then), so a scan-join with 1 to 4 picks
    /// doesn't read as 0 and land on #.
    private var followsSoFar: Int {
        let feed = FeedService.shared
        let followed = Set(feed.followedPubkeys)
        let waiting = Set(feed.pendingFollowActions.filter { $0.follow && $0.account == feed.currentSnapshotKey() }.map(\.pubkey))
        return followed.union(waiting).subtracting([account]).count
    }

    /// Topics: "Show posts". Follows the picked hashtags (one published
    /// list), then opens the topic feed behind the hint. A save that fails
    /// keeps the topic card up with the reason and a retry, instead of the
    /// chips quietly flipping back over an empty feed.
    func showPosts(topics: [String]) {
        let interests = InterestListService.shared
        let new = topics.filter { !interests.isFollowing($0) }
        guard !new.isEmpty else { openTopicFeed(); return }
        guard !savingTopics else { return }
        savingTopics = true
        topicSaveError = nil
        let account = self.account
        Task { @MainActor [weak self] in
            let saved = await interests.setFollowing(new, true)
            guard let self else { return }
            self.savingTopics = false
            guard self.phase == .topics, self.account == account else { return }
            if saved {
                self.openTopicFeed()
            } else {
                self.topicSaveError = FillYourFeedGuide.topicSaveFailedText(
                    noRelayList: FeedService.activeAccountHasNoRelayList)
            }
        }
    }

    /// The topics can't be saved for an account with no relay list, however
    /// often it tries: on without them. To Global with nobody followed yet,
    /// since Discover is built from who you follow.
    var canGoOnWithoutTopics: Bool { topicSaveError != nil && FeedService.activeAccountHasNoRelayList }

    func goOnWithoutTopics() {
        topicSaveError = nil
        FeedService.shared.switchMode(followsSoFar == 0 ? .global : .discovery)
        phase = .browsing
    }

    private func openTopicFeed() {
        topicSaveError = nil
        FeedService.shared.switchMode(.hashtags)
        phase = .hint
    }

    /// Hint: "Got it".
    func dismissHint() { phase = .browsing }

    /// "Your web of trust is built": open Discover to find more people, put
    /// the meter away and start the Feeds tutorial there. The picked topics
    /// stay followed (Logen: keep them, don't ask).
    /// The Feeds tutorial and the notification ask wait until Discover
    /// shows its first posts (DiscoverHandoff), not over a blank screen.
    func goToDiscover() {
        discoverHandoff.open(next: TutorialCenter.shared.next(after: .fillYourVault))
        holdOtherTutorials()
        FeedService.shared.switchMode(.discovery)
        closeGuide()
        discoverRowsShown(FeedService.shared.filteredNotes.count)
    }

    private func discoverRowsShown(_ rows: Int) {
        guard discoverHandoff.holds else { return }
        let next = discoverHandoff.rowsShown(rows, onDiscover: FeedService.shared.feedMode == .discovery)
        guard !discoverHandoff.holds else { return }
        holdOtherTutorials()
        if let next { TutorialCenter.shared.replay(next) }
    }

    /// The bolt has crossed the meter: show the web-of-trust card, unless
    /// the meter was closed (or the account switched) while it ran.
    func showReadyCard() {
        guard celebrateVaultMaster else { return }
        celebrateVaultMaster = false
        meterCollapsed = false
        phase = .ready
    }

    /// Fill your vault is done once 5 are followed, but its bolt and
    /// "built" card are still up: no page tutorial may start over them.
    private func holdOtherTutorials() {
        TutorialCenter.shared.held = celebrateVaultMaster || phase == .ready || discoverHandoff.holds
    }

    /// Skip, "Not now", the meter's close button or "Hide the meter": the
    /// guide closes (done past 5, skipped below) and the meter goes away.
    func closeGuide() {
        guard canLeave else { return }
        if TutorialCenter.shared.isActive(.fillYourVault) { close() }
        meterStore.set(false, account: account)
        meterOn = false
        profileCardPubkey = nil
        topicSaveError = nil
        celebrateVaultMaster = false
        phase = .off
    }

    /// Closing the guide by hand: done past 5, skipped below.
    func close() {
        switch FillYourVaultRule.onClose(count: meter.count) {
        case .done: TutorialCenter.shared.finish(.fillYourVault, account: account)
        default: TutorialCenter.shared.skip(.fillYourVault, account: account)
        }
    }

    // MARK: - State

    private func loadMeterState() {
        let account = self.account
        if loadedAccount != nil { TutorialCenter.shared.accountSwitched() }
        loadedAccount = account
        // The other account's guide and bolt don't carry over. Its status is
        // left alone, so an unfinished guide comes back with its account.
        if wasActive, guideAccount != account {
            TutorialCenter.shared.stop(.fillYourVault)
            wasActive = false
        }
        celebrateVaultMaster = false
        // Built once means the meter's job is done. Its switch outlived the
        // guide whenever the last card was never pressed (quit, account
        // switch), and the gold bar then came back at every launch.
        let stored = meterStore.isOn(account: account)
        meterOn = FillYourFeedGuide.keepsMeter(stored: stored, built: masterStore.isEarned(owner: account))
        if stored && !meterOn { meterStore.set(false, account: account) }
        required = requiredStore.isRequired(account: account)
        meterCollapsed = false
        profileCardPubkey = nil
        topicSaveError = nil
        // Another account: the old one's Discover wait doesn't carry over.
        if discoverHandoff.holds {
            discoverHandoff.cancel()
            holdOtherTutorials()
        }
        if !TutorialCenter.shared.isActive(.fillYourVault) { phase = .off }
    }

    private func followEngine() {
        // objectWillChange fires before the change lands.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let active = TutorialCenter.shared.isActive(.fillYourVault)
            defer { self.wasActive = active }
            self.recheckAfterReset(active: active)
            guard active, !self.wasActive else { return }
            self.guideAccount = self.account
            let entry = FillYourFeedGuide.entryPhase(meterOn: self.meterOn)
            self.phase = entry
            // Back mid-guide after a relaunch: their topic feed, where they
            // were finding people, not a Following with only a few in it.
            if entry == .browsing, self.meter.count < VaultMeter.goal,
               !InterestListService.shared.hashtags.isEmpty {
                FeedService.shared.switchMode(.hashtags)
            }
        }
    }

    /// Show All Again forgets this guide too. The others wait for it, so
    /// decide on it now: done quietly for an account past 5, shown to the
    /// rest. Its old cards and meter go first.
    private func recheckAfterReset(active: Bool) {
        let revision = TutorialCenter.shared.revision
        guard revision != seenRevision else { return }
        seenRevision = revision
        guard !active, TutorialCenter.shared.status(.fillYourVault, account: account) == .notStarted else { return }
        celebrateVaultMaster = false
        phase = .off
        update()
    }

    private func update() {
        let feed = FeedService.shared
        let account = self.account
        // First, so nothing below reads the last account's meter.
        if loadedAccount != account { loadMeterState() }
        // The feed still holds the last account's follows: nothing of this
        // one's to count yet. It publishes again once it has moved over.
        let isOwnFeed = FillYourVaultRule.countsFor(feed: feed.loadedSnapshotNpub, active: feed.currentSnapshotKey())
        meter = VaultMeter(follows: isOwnFeed ? feed.followedPubkeys : [], owner: account,
                           masterEarned: masterStore.isEarned(owner: account))

        let known = isOwnFeed && feed.followListIsKnown && !account.isEmpty
        let previous = lastCount?.account == account ? lastCount?.count : nil
        if known { lastCount = (account, meter.count) }
        if known, required, meter.count >= VaultMeter.goal {
            requiredStore.set(false, account: account)
            required = false
        }

        if known, masterStore.record(meter, owner: account) {
            meter = VaultMeter(follows: feed.followedPubkeys, owner: account, masterEarned: true)
            // Only the guide's people get the bolt; someone who never saw
            // the meter just has it recorded.
            if meterOn { celebrateVaultMaster = true }
        }

        let center = TutorialCenter.shared
        switch FillYourVaultRule.onFollowsChanged(
            listKnown: known, previousCount: previous, count: meter.count,
            status: center.status(.fillYourVault, account: account),
            isActive: center.isActive(.fillYourVault),
            browsing: phase == .hint || phase == .browsing
        ) {
        case .none: break
        case .start: center.startIfEligible(.fillYourVault, account: account)
        case .finishSilently: center.finishQuietly(.fillYourVault, account: account)
        case .finish:
            center.finish(.fillYourVault, account: account)
            profileCardPubkey = nil
            // With the meter up, the bolt plays first and opens the card.
            if !celebrateVaultMaster { phase = .ready }
        }
    }
}
