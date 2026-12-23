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
        guard let own = await ownRelays(key, nostr: nostr) else { return nil }
        async let meta = newest(PodcastDiscoveryKind.nativeShow, key, own: own, nostr: nostr)
        async let kind0 = asMe ? nil : newest(0, key, own: own, nostr: nostr)
        let (event, profile) = await (meta, kind0)
        return PodcastShowReading.toSave(
            have, own: own,
            show: event.map { PodcastShowOriginal(tags: $0.tags, content: $0.content, createdAt: $0.created_at) },
            profile: profile?.map(Self.profile))
    }

    /// Which of the show's relay list (10002) and server list (10063) it has
    /// never had. An edit sends only those: one that is out is never written
    /// over, and one that couldn't be read may be out.
    static func missingLists(show: String, nostr: NostrService = .shared) async -> Set<Int> {
        let key = show.lowercased()
        guard let own = await ownRelays(key, nostr: nostr) else { return [] }
        async let relays = newest(10002, key, own: own, nostr: nostr)
        async let servers = newest(10063, key, own: own, nostr: nostr)
        var missing: Set<Int> = []
        for (kind, lookup) in await [(10002, relays), (10063, servers)] {
            if case .none = ListMerge.editBase(lookup, held: nil, own: own, createdAt: { $0.created_at }) { missing.insert(kind) }
        }
        return missing
    }

    /// The relays that hold a show: the write relays of its own relay list
    /// (the owner's for an "as me" show), or where this app sends shows when
    /// it has none. nil when it has one that can't be used.
    private static func ownRelays(_ key: String, nostr: NostrService) async -> [String]? {
        let known = NostrService.ownListRelays(for: key)
        if !known.isEmpty { return known }
        let sent = ConfigService.shared.config.showRelayListWriteRelays
        let list = await nostr.lookupNewestReplaceable(kind: 10002, for: key, alsoAsk: ask(sent), skipAhead: true,
                                                       endAfterFound: RelayIndexers.ownListFoundGrace)
        if list.event == nil, list.ahead { return nil }
        let write = ListMerge.ownRelays(published: PodcastShowReading.writeRelays(list.event?.tags ?? []),
                                        unusable: { NostrService.isLoopbackRelay($0) || HavenConfig.isDeadRelay($0) })
        return write.isEmpty ? sent : write
    }

    private static func newest(_ kind: Int, _ key: String, own: [String], nostr: NostrService) async -> ReplaceableLookup<NostrEvent> {
        await nostr.lookupNewestReplaceable(kind: kind, for: key, alsoAsk: ask(own), skipAhead: true)
    }

    /// An indexer gives a show on one relay its second answer. Not
    /// user.kindpag.es: it says "none" later than a lookup waits.
    private static func ask(_ own: [String]) -> [String] {
        own + ConfigService.shared.config.readRelays + RelayIndexers.all.filter { $0 != "wss://user.kindpag.es" }
    }

    private static func profile(_ e: NostrEvent) -> PodcastShowOriginal.Profile {
        .init(content: e.content, tags: e.tags, createdAt: e.created_at)
    }
}
