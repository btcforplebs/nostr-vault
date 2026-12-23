import Foundation

/// Reads one of your shows before it is edited: its newest 10154 and, for a
/// show with its own key, that key's kind 0, straight from the relays. The
/// form edits these events (`PodcastShowOriginal`), so nothing the form
/// doesn't show is lost.
@MainActor
enum PodcastShowDetails {
    /// `known`: this device has seen the show out. `hasDraft`: details typed
    /// for it are saved here.
    static func load(show: String, owner: String, known: Bool, hasDraft: Bool, nostr: NostrService = .shared) async -> PodcastShowReading {
        let key = show.lowercased()
        let asMe = ShowPublishFlow.isAsMe(show: key, owner: owner)
        let read = ConfigService.shared.config.readRelays
        let meta = await nostr.lookupNewestReplaceable(kind: PodcastDiscoveryKind.nativeShow, for: key, alsoAsk: read)
        guard let event = meta.event else {
            let list = try? await PodcastPublisher.currentOwnerList(owner, nostr: nostr)
            return .missing(answered: meta.answered, confirmedNone: meta.confirmedNone, hasDraft: hasDraft,
                            listed: list.map { $0.contains(key) },
                            known: known || meta.ahead || (asMe && AsMeShowStore.has(owner)))
        }
        var profile: PodcastShowOriginal.Profile?
        if !asMe {
            let found = await nostr.lookupNewestReplaceable(kind: 0, for: key, alsoAsk: read)
            if let e = found.event {
                profile = .init(content: e.content, tags: e.tags)
            } else if !PodcastShowReading.hasNoProfile(showFrom: meta.from, profileAnsweredBy: found.answeredBy, ahead: found.ahead) {
                return .unread
            }
        }
        return .found(PodcastShowOriginal(tags: event.tags, content: event.content, profile: profile))
    }
}
