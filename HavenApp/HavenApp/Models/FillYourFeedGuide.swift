import Foundation

/// The "Fill your feed" guide's screens and the rules for moving between
/// them. No UI here, so the flow is tested on its own; the overlay draws
/// whatever `phase` says. The tutorial ID stays `fill-your-vault` (it is the
/// storage key); people see "Fill your feed". Android: FillYourFeedGuide.kt.
enum FillYourFeedPhase: Equatable {
    /// Nothing from the guide on screen (the meter may still show).
    case off
    /// "Fill your feed": you → your follows → their follows.
    case intro
    /// "What are you into?": the topic chips.
    case topics
    /// "Find people you like": the small hint over the topic feed.
    case hint
    /// No card; the person is browsing with the meter.
    case browsing
    /// "Your web of trust is built", shown once at 5 follows. Its button
    /// opens Discover and starts the Feeds tutorial.
    case ready
}

enum FillYourFeedGuide {
    /// Where the guide opens when the tutorial engine starts it. Someone who
    /// already got past the intro (the meter is on) and relaunched mid-way
    /// goes straight back to the feed rather than seeing the intro again.
    static func entryPhase(meterOn: Bool) -> FillYourFeedPhase {
        meterOn ? .browsing : .intro
    }

    /// Where "Let's fill it" goes. The topic (#) feed is only for a key that
    /// follows nobody yet: it is the one place such a key finds people. With
    /// 1 to 4 follows (joined by scan, or picked fewer people than offered)
    /// it skips # and browses Discover with the meter until 5, so nobody
    /// with a follow list lands on # before 5 (Logen 2026-11-26 70edd8f4).
    /// At 5 or more (a replay) only the last card is left.
    /// Android: FillYourFeedGuide.afterIntro.
    static func afterIntro(follows: Int) -> FillYourFeedPhase {
        if follows >= VaultMeter.goal { return .ready }
        return follows == 0 ? .topics : .browsing
    }

    /// Whether a saved meter still belongs on screen. Once the web of trust
    /// was built (`VaultMasterStore`) it never comes back by itself, also for
    /// someone who quit before the last card.
    static func keepsMeter(stored: Bool, built: Bool) -> Bool { stored && !built }

    /// Built: the meter has a close button where the fold arrow was.
    static func showsClose(_ meter: VaultMeter, canLeave: Bool) -> Bool {
        meter.stage == .master && canLeave
    }

    /// Whether the meter is drawn. It belongs to the guide's people: it is
    /// on from "Let's fill it" until they hide it, so an account the guide
    /// finished quietly (it already followed 5) never sees one.
    static func showsMeter(phase: FillYourFeedPhase, meterOn: Bool) -> Bool {
        guard meterOn else { return false }
        switch phase {
        case .intro, .topics: return false
        case .off, .hint, .browsing, .ready: return true
        }
    }

    /// The ready card's "people your follows bring in". The tally stops at
    /// `ContactManager.extendedNetworkCap`, so a count at the cap reads
    /// "500+", never an exact 500 (first-run report 12-03, Apple-8c).
    /// Android: FillYourFeedGuide.reachText.
    static func reachText(count: Int, cap: Int) -> String {
        count >= cap ? "\(cap.formatted())+" : count.formatted()
    }

    /// While the meter is up, tapping a person opens the small profile card,
    /// so they can look before they follow.
    static func opensProfileCard(meterShowing: Bool) -> Bool { meterShowing }

    /// The topic step's button.
    static func showPostsTitle(selected: Int) -> String {
        selected == 0 ? "Pick at least one" : "Show posts (\(selected))"
    }

    /// The topic step's button while its save runs, and after one failed.
    static let savingTopicsTitle = "Saving…"
    static let retryTopicsTitle = "Try again"
    /// Under it for an account with no relay list, whose save can't work.
    static let withoutTopicsTitle = "Go on without topics"

    /// Under the topic step's button when the interest list (10015) save
    /// failed. Nothing was saved, so the topics stay picked for a retry.
    static func topicSaveFailedText(noRelayList: Bool) -> String {
        noRelayList
            ? "Your topics weren't saved: this account has no relay list yet. Go on without them, or try again in a moment."
            : "Your topics weren't saved: not enough relays answered. Check your connection and try again."
    }

    /// The meter's two lines.
    static func meterTitle(_ meter: VaultMeter, compact: Bool) -> String {
        if meter.stage == .master { return masterTitle }
        return compact ? meter.compactProgressText : meter.progressText
    }

    /// While filling it says how many are left ("2 more to go"), so a new
    /// account that can't leave the guide yet sees what it is waiting for.
    static func meterSubtitle(_ meter: VaultMeter) -> String {
        switch meter.stage {
        case .filling: return "\(left(meter.count)) more to go"
        case .master: return "\(VaultMeter.goal) people followed"
        }
    }

    /// Follows still needed for 5.
    static func left(_ count: Int) -> Int { max(VaultMeter.goal - count, 0) }

    /// Whether the guide can be skipped, dismissed or its meter hidden. A key
    /// made by New to Nostr on this device (`FeedGuideRequiredStore`) has to
    /// reach 5 follows first, on every path, topics included (Logen
    /// 2026-11-27 fc2719f6). Every other account keeps its way out.
    /// Android: FillYourFeedGuide.canLeave.
    static func canLeave(required: Bool, count: Int) -> Bool {
        !required || count >= VaultMeter.goal
    }

    /// The collapsed pill: "3/5", or the title once built.
    static func pillText(_ meter: VaultMeter) -> String {
        meter.stage == .master ? masterTitle : meter.compactProgressText
    }

    /// Fraction of the pill's ring: progress toward 5.
    static func ringFraction(_ meter: VaultMeter) -> Double {
        meter.stage == .master ? 1 : Double(min(meter.count, VaultMeter.goal)) / Double(VaultMeter.goal)
    }

    /// The meter and pill at 5 (Logen: plain trust wording).
    static let masterTitle = "Web of trust"

    /// The one-time card at 5.
    static let readyTitle = "Your web of trust is built"
    /// The card's button: Discover, where the Feeds tutorial starts.
    static let readyButton = "Next: Discover people"
}

/// Per account: whether the meter is on. Set on "Let's fill it", cleared by
/// its close button, "Hide the meter", Skip, "Not now", the last card's
/// button, or the first launch after 5 follows (`keepsMeter`). Kept so a
/// relaunch mid-guide resumes on the feed with the meter.
struct FeedMeterStore {
    let store: TutorialStore

    private func key(_ account: String) -> String { "fillYourFeed.meter.\(account)" }

    func isOn(account: String) -> Bool {
        !account.isEmpty && store.string(forKey: key(account)) == "on"
    }

    func set(_ on: Bool, account: String) {
        guard !account.isEmpty else { return }
        store.set(on ? "on" : "off", forKey: key(account))
    }
}

/// Per account: the guide must reach 5 follows before it can be left. Set
/// only by New to Nostr setup for the key it just made, so accounts that
/// existed before, or were imported, are never held. Cleared at 5.
struct FeedGuideRequiredStore {
    let store: TutorialStore

    private func key(_ account: String) -> String { "fillYourFeed.required.\(account)" }

    func isRequired(account: String) -> Bool {
        !account.isEmpty && store.string(forKey: key(account)) == "on"
    }

    func set(_ on: Bool, account: String) {
        guard !account.isEmpty else { return }
        store.set(on ? "on" : nil, forKey: key(account))
    }
}
