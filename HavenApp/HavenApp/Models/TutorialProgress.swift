import Foundation

/// Every guided tutorial in the app. The raw value is the storage key, so
/// never rename one: a renamed tutorial shows again to everyone who saw it.
enum TutorialID: String, CaseIterable, Codable {
    case fillYourVault = "fill-your-vault"
    case feeds
    case wot
    case vault
    case walletConnect = "wallet-connect"
    case pocketRelay = "pocket-relay"
    /// The cards shown while "I use Nostr" imports your notes. They teach
    /// what Vault and Pocket relay would, so finishing them covers those.
    case importTour = "import-tour"

    /// Fill your vault is about one account's follows, so a second account
    /// gets it again. The page tutorials teach the app, so one run covers
    /// every account on the device.
    var isPerAccount: Bool { self == .fillYourVault }

    /// Bump when a page changes enough that people who saw the old
    /// tutorial should see the new one once. A stored status from an older
    /// version reads as `notStarted`.
    var version: Int { 1 }

    /// Tutorials whose lessons this one already gave. Finishing it marks
    /// them done too, so nobody hears the same thing twice.
    var covers: [TutorialID] {
        self == .importTour ? [.vault, .pocketRelay] : []
    }

    /// Runs inside setup, before there's a feed or a Fill your vault to
    /// wait for.
    var runsDuringSetup: Bool { self == .importTour }
}

enum TutorialStatus: String, Codable {
    case notStarted, skipped, done
}

/// Where tutorial progress is kept. UserDefaults in the app; a dictionary
/// in tests.
protocol TutorialStore: AnyObject {
    func string(forKey key: String) -> String?
    func set(_ value: String?, forKey key: String)
}

/// The rules for when a tutorial may show, with no UI in it so they can be
/// tested on their own. `TutorialCenter` publishes the result to the app.
struct TutorialProgress {
    static let keyPrefix = "tutorial."

    let store: TutorialStore
    /// The one tutorial on screen, if any. Only one at a time.
    private(set) var active: TutorialID?
    /// Set while Fill your vault's bolt or "web of trust is built" card is
    /// up. Fill your vault is already done by then, so nothing else is
    /// active, but no page tutorial may start over that card.
    var held = false
    /// Tutorials waiting for the part of the screen their card points at,
    /// and the card each is on. One is put here when its page is left
    /// half-way, so the next page's tutorial can start; it comes back with
    /// the page. Kept for this launch only: an unfinished one starts over
    /// after a relaunch.
    private(set) var waiting: [TutorialID: Waiting] = [:]

    struct Waiting: Equatable {
        var step = 0
        /// Asked for in Settings: comes back even though it was done before.
        var replayed = false
    }
    /// The active one was asked for in Settings or by another's Next button.
    private(set) var activeIsReplay = false

    init(store: TutorialStore) {
        self.store = store
    }

    static func key(_ id: TutorialID, account: String) -> String {
        id.isPerAccount ? "\(keyPrefix)\(id.rawValue).\(account)" : "\(keyPrefix)\(id.rawValue)"
    }

    /// Stored as "<status>@<version>", so a version bump reads as not started.
    func status(_ id: TutorialID, account: String) -> TutorialStatus {
        guard let raw = store.string(forKey: Self.key(id, account: account)) else { return .notStarted }
        let parts = raw.split(separator: "@", maxSplits: 1)
        guard parts.count == 2,
              let status = TutorialStatus(rawValue: String(parts[0])),
              Int(parts[1]) == id.version else { return .notStarted }
        return status
    }

    /// Whether `id` may show on its own right now: not seen at this version,
    /// nothing else on screen or held, and, for
    /// the page tutorials, Fill your vault finished or skipped first so a new
    /// account never gets two in a row.
    func isEligible(_ id: TutorialID, account: String) -> Bool {
        guard !account.isEmpty,
              active == nil,
              !held,
              status(id, account: account) == .notStarted else { return false }
        if id != .fillYourVault && !id.runsDuringSetup {
            return status(.fillYourVault, account: account) != .notStarted
        }
        return true
    }

    @discardableResult
    mutating func startIfEligible(_ id: TutorialID, account: String) -> Bool {
        guard isEligible(id, account: account) else { return false }
        active = id
        activeIsReplay = false
        waiting[id] = nil
        return true
    }

    /// A page asked for `id` before what its card points at was on screen.
    mutating func wait(_ id: TutorialID, account: String) {
        guard waiting[id] == nil, status(id, account: account) == .notStarted else { return }
        waiting[id] = Waiting()
    }

    /// The active tutorial's page was left: it waits there on `step`.
    mutating func putAway(step: Int) {
        guard let id = active, !id.isPerAccount, !id.runsDuringSetup else { return }
        waiting[id] = Waiting(step: step, replayed: activeIsReplay)
        active = nil
    }

    /// What a waiting tutorial points at is on screen: it shows, unless
    /// something else is up. Returns the card it was on.
    mutating func resume(_ id: TutorialID, account: String) -> Int? {
        guard let entry = waiting[id], active == nil, !held, !account.isEmpty,
              entry.replayed || isEligible(id, account: account) else { return nil }
        waiting[id] = nil
        active = id
        activeIsReplay = entry.replayed
        return entry.step
    }

    /// From Settings: shows `id` now, replacing whatever is on screen. Its
    /// saved status is left alone until it's finished or skipped again.
    mutating func replay(_ id: TutorialID) {
        active = id
        activeIsReplay = true
        waiting[id] = nil
    }

    /// Done, and so is everything it covers. Only call this when the cards
    /// were actually seen; closing early is `skip`.
    mutating func finish(_ id: TutorialID, account: String) {
        close(id, as: .done, account: account)
        for covered in id.covers where status(covered, account: account) == .notStarted {
            close(covered, as: .done, account: account)
        }
    }

    mutating func skip(_ id: TutorialID, account: String) {
        close(id, as: .skipped, account: account)
    }

    /// Off the screen with nothing saved: its account was switched away.
    mutating func stop(_ id: TutorialID) {
        if active == id { active = nil }
    }

    /// Forget every tutorial's status for this account (and the device-wide
    /// ones), so each shows again on its page.
    mutating func resetAll(account: String) {
        for id in TutorialID.allCases {
            store.set(nil, forKey: Self.key(id, account: account))
        }
        active = nil
        waiting = [:]
    }

    private mutating func close(_ id: TutorialID, as status: TutorialStatus, account: String) {
        if !account.isEmpty {
            store.set("\(status.rawValue)@\(id.version)", forKey: Self.key(id, account: account))
        }
        waiting[id] = nil
        if active == id { active = nil }
    }
}
