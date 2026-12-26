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
    /// case it changed elsewhere. nil when too few of the show's own relays
    /// answered to know it: a single relay may send an old copy, and an edit
    /// of that one would replace the newer.
    static func reread(_ have: PodcastShowOriginal, show: String, owner: String,
                       nostr: NostrService = .shared) async -> PodcastShowOriginal? {
        let key = show.lowercased()
        let asMe = ShowPublishFlow.isAsMe(show: key, owner: owner)
        guard let relays = await relays(of: key, nostr: nostr) else { return nil }
        async let meta = newest(PodcastDiscoveryKind.nativeShow, key, relays, nostr: nostr)
        async let kind0 = asMe ? nil : newest(0, key, relays, nostr: nostr)
        let (event, profile) = await (meta, kind0)
        return PodcastShowReading.toSave(
            have, relays: relays,
            show: event.map { PodcastShowOriginal(tags: $0.tags, content: $0.content, createdAt: $0.created_at) },
            profile: profile?.map(Self.profile))
    }

    /// Which of the show's relay list (10002) and server list (10063) it has
    /// never had. An edit sends only those: one that is out is never written
    /// over, and one that couldn't be read may be out.
    static func missingLists(show: String, relays: PodcastShowReading.Relays, nostr: NostrService = .shared) async -> Set<Int> {
        let key = show.lowercased()
        var missing: Set<Int> = []
        // A relay list known here is out, whatever the relays asked now say.
        for kind in relays.listed ? [10063] : [10002, 10063] {
            let lookup = await newest(kind, key, relays, nostr: nostr)
            if case .none = PodcastShowReading.base(lookup, held: nil, relays: relays, createdAt: { $0.created_at }) { missing.insert(kind) }
        }
        return missing
    }

    /// The relays that hold a show: the write relays of its own relay list
    /// (the owner's for an "as me" show), or where this app sends shows when
    /// it has none. nil when it has one that can't be used.
    static func relays(of show: String, nostr: NostrService = .shared) async -> PodcastShowReading.Relays? {
        let key = show.lowercased()
        let sent = ConfigService.shared.config.showRelayListWriteRelays
        let known = NostrService.ownListRelays(for: key)
        if !known.isEmpty { return .init(own: known, listed: true, sent: sent) }
        let list = await nostr.lookupNewestReplaceable(kind: 10002, for: key, alsoAsk: ask + sent, skipAhead: true,
                                                       endAfterFound: RelayIndexers.ownListFoundGrace)
        if list.event == nil, list.ahead { return nil }
        let write = ListMerge.ownRelays(published: PodcastShowReading.writeRelays(list.event?.tags ?? []),
                                        unusable: { NostrService.isLoopbackRelay($0) || HavenConfig.isDeadRelay($0) })
        return .init(own: write.isEmpty ? sent : write, listed: list.event != nil, sent: sent)
    }

    private static func newest(_ kind: Int, _ key: String, _ relays: PodcastShowReading.Relays,
                               nostr: NostrService) async -> ReplaceableLookup<NostrEvent> {
        await nostr.lookupNewestReplaceable(kind: kind, for: key, alsoAsk: relays.own + relays.sent + ask, skipAhead: true)
    }

    /// An indexer gives a show on one relay its second answer. Not
    /// user.kindpag.es: it says "none" later than a lookup waits.
    private static var ask: [String] {
        ConfigService.shared.config.readRelays + RelayIndexers.all.filter { $0 != "wss://user.kindpag.es" }
    }

    private static func profile(_ e: NostrEvent) -> PodcastShowOriginal.Profile {
        .init(content: e.content, tags: e.tags, createdAt: e.created_at)
    }
}
