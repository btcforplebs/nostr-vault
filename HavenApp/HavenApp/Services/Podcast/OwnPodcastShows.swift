import Foundation

/// The active account's own Nostr shows (the show keys this device holds,
/// `ShowKeyStore`), loaded once per account switch or page change and shared
/// by "Shows you publish" and "New episodes", so your own episodes play and
/// match a search without subscribing to your own show.
@MainActor
final class OwnPodcastShows: ObservableObject {
    static let shared = OwnPodcastShows()
    @Published private(set) var keys: [String] = []

    func refresh() async {
        let owner = ConfigService.shared.activeAccountHexPubkey.lowercased()
        let found = owner.isEmpty ? [] : ShowKeyStore.shows(owner: owner)
        if found != keys { keys = found }
        let loader = PodcastNostrShowLoader.shared
        for key in found where loader.show(key) == nil { await loader.load(key) }
    }
}
