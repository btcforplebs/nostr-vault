import Foundation
import Combine

/// State for the By person feed. By person is the Following feed grouped by
/// author: under it the feed mode stays `.following`, so the reads, relays
/// and paging are exactly Following's and nothing new is fetched. This only
/// holds the view choice, the person open, and last-seen times.
/// Android twin: ui/screens/feed/byperson/ByPersonStore.kt.
@MainActor
final class ByPersonStore: ObservableObject {
    static let shared = ByPersonStore()
    static let onKey = "feed.byPerson.on.v1"

    /// The picker's "By person" choice lives in UserDefaults under `onKey`
    /// (FeedView reads it with @AppStorage, so only a toggle redraws it).
    /// Cleared when any other feed is picked.
    static var isOn: Bool {
        get { UserDefaults.standard.bool(forKey: onKey) }
        set { UserDefaults.standard.set(newValue, forKey: onKey) }
    }

    /// The person whose notes are showing, if one is open.
    @Published var openPubkey: String?
    @Published private(set) var seen: [String: Int64] = [:]

    /// The people list, rebuilt only when its inputs change.
    let rowsMemo = ByPersonRowsMemo()

    private let seenStore = ByPersonSeenStore(defaults: .standard)
    private var account = ""
    private var cancellables = Set<AnyCancellable>()

    private init() {
        ConfigService.shared.$activeAccountHexPubkey
            .removeDuplicates()
            .sink { [weak self] hex in
                guard let self else { return }
                self.account = hex
                self.seen = self.seenStore.load(account: hex)
                self.openPubkey = nil
            }
            .store(in: &cancellables)
        // Any other feed picked anywhere (tab menu, dashboard tile) leaves By person.
        FeedService.shared.$feedMode
            .removeDuplicates()
            .sink { [weak self] mode in
                guard mode != .following else { return }
                if Self.isOn { Self.isOn = false }
                self?.openPubkey = nil
            }
            .store(in: &cancellables)
    }

    /// Makes the store, and with it the sink that clears a stale `isOn`
    /// when the app starts on another feed. Called when the feed first
    /// shows and when a feed is picked outside FeedView.
    static func start() { _ = shared }

    /// Following picked explicitly anywhere but the By person choice
    /// (dashboard tile, Mac menu-bar tab menu): show the plain timeline.
    /// The feed mode is already `.following` under By person, so the mode
    /// sink never fires for this.
    static func leave() {
        if isOn { isOn = false }
        shared.openPubkey = nil
    }

    /// By person picked outside FeedView (dock hold menu, Mac tab menu):
    /// start at the list of people. The caller switches to Following.
    static func enter() {
        shared.openPubkey = nil
        if !isOn { isOn = true }
    }

    /// Open a person: their notes show and they count as seen up to their newest note.
    func open(_ pubkey: String, notes: [FeedNote]) {
        markSeen(pubkey, notes: notes)
        openPubkey = pubkey
    }

    func markSeen(_ pubkey: String, notes: [FeedNote]) {
        let next = ByPersonFeed.markedSeen(pubkey, notes: notes, lastSeen: seen)
        guard next != seen else { return }
        seen = next
        seenStore.save(next, account: account)
    }
}

/// How By person appears in the feed pickers.
enum ByPersonChoice {
    static let title = FeedMenuEntry.byPersonTitle
    static let symbolName = FeedMenuEntry.byPersonSymbol
    /// Picker tag and stored raw value; not a FeedMode raw value, so it
    /// can't collide with one.
    static let tag = FeedMenuEntry.byPersonRaw
}
