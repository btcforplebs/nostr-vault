import Foundation

/// The active account's own Nostr shows (the show keys this device holds,
/// `ShowKeyStore`, plus the account itself when it is an "as me" show), loaded once per account switch or page change and shared
/// by "Shows you publish" and "New episodes", so your own episodes play and
/// match a search without subscribing to your own show.
@MainActor
final class OwnPodcastShows: ObservableObject {
    static let shared = OwnPodcastShows()
    @Published private(set) var keys: [String] = []
    private var checkedAsMe: Set<String> = []

    func refresh() async {
        let owner = ConfigService.shared.activeAccountHexPubkey.lowercased()
        var found = owner.isEmpty ? [] : ShowKeyStore.shows(owner: owner)
        // An "as me" show is the account itself: no show key to find. One
        // relay check per account a session, until it is known.
        if !owner.isEmpty, !AsMeShowStore.has(owner), !checkedAsMe.contains(owner) {
            checkedAsMe.insert(owner)
            _ = await PodcastPublisher.asMeSlot(owner)
        }
        if AsMeShowStore.has(owner), !found.contains(owner) { found.insert(owner, at: 0) }
        if found != keys { keys = found }
        let loader = PodcastNostrShowLoader.shared
        for key in found where loader.show(key) == nil { await loader.load(key) }
    }
}
