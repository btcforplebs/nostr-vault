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
                            listed: list.map { $0.shows.contains(key) },
                            known: known || meta.ahead || (asMe && AsMeShowStore.has(owner)))
        }
        var profile: PodcastShowOriginal.Profile?
        if !asMe {
            let found = await nostr.lookupNewestReplaceable(kind: 0, for: key, alsoAsk: read)
            if let e = found.event {
                profile = Self.profile(e)
            } else if !PodcastShowReading.hasNoProfile(showFrom: meta.from, profileAnsweredBy: found.answeredBy, ahead: found.ahead) {
                return .unread
            }
        }
        return .found(PodcastShowOriginal(tags: event.tags, content: event.content, createdAt: event.created_at, profile: profile))
    }

    /// Right before a save: the newest copy of a show the form has open, in
    /// case it changed elsewhere. What can't be read stays as it was opened.
    static func reread(_ have: PodcastShowOriginal, show: String, owner: String,
                       nostr: NostrService = .shared) async -> PodcastShowOriginal {
        let key = show.lowercased()
        let read = ConfigService.shared.config.readRelays
        async let meta = nostr.lookupNewestReplaceable(kind: PodcastDiscoveryKind.nativeShow, for: key, alsoAsk: read).event
        async let kind0 = ShowPublishFlow.isAsMe(show: key, owner: owner)
            ? nil : nostr.lookupNewestReplaceable(kind: 0, for: key, alsoAsk: read).event
        let (event, profile) = await (meta, kind0.map(Self.profile))
        return PodcastShowOriginal(tags: event?.tags ?? have.tags, content: event?.content ?? have.content,
                                   createdAt: event?.created_at ?? have.createdAt, profile: profile).newest(with: have)
    }

    private static func profile(_ e: NostrEvent) -> PodcastShowOriginal.Profile {
        .init(content: e.content, tags: e.tags, createdAt: e.created_at)
    }
}
