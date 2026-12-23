import Foundation

/// What reading one of your shows found, and what may be done with it. A
/// show that couldn't be read is never an empty one: saving it as new would
/// replace it and give it another ID (NV_HIDDEN_BUG_HUNT_APPLE_PAGES 14).
enum PodcastShowReading: Equatable {
    /// Out on a relay: edit this copy.
    case found(PodcastShowOriginal)
    /// Never published: a show whose setup wasn't finished.
    case notOut
    /// It may exist, but it couldn't be read. Not editable now.
    case unread

    /// No 10154 came back. `answered`: relays that answered; `confirmedNone`:
    /// every relay asked did. One is enough only for a show whose unfinished
    /// setup is on this device (`hasDraft`): with nothing here, a relay that
    /// is down may be the one holding the show. `listed`:
    /// whether your list of shows names it, nil when that couldn't be read
    /// (it is listed only once it is out). `known`: this device has seen it out.
    static func missing(answered: Int, confirmedNone: Bool, hasDraft: Bool, listed: Bool?, known: Bool) -> PodcastShowReading {
        (confirmedNone || (hasDraft && answered > 0)) && listed == false && !known ? .notOut : .unread
    }

    /// The show key's kind 0 didn't come back. It has none only when every
    /// relay that holds the show said so; else a save would replace it unseen.
    static func hasNoProfile(showFrom: Set<String>, profileAnsweredBy: Set<String>, ahead: Bool) -> Bool {
        !ahead && !showFrom.isEmpty && showFrom.isSubset(of: profileAnsweredBy)
    }

    /// The relays holding a show. `listed`: from its own relay list, else
    /// where this app sends shows (`sent`).
    struct Relays: Equatable {
        var own: [String]
        var listed: Bool
        var sent: [String]
    }

    /// `ListMerge.editBase` for a show: its own relays that can't be reached
    /// at all don't count, or one dead relay in its list would stop every
    /// edit for good. With all of them gone, the relays this app sends shows
    /// to decide. It still takes one of those and two answers in all, and a
    /// relay that is only slow still counts.
    static func base<Event>(_ lookup: ReplaceableLookup<Event>, held: Event?, relays: Relays,
                            now: Int64 = Int64(Date().timeIntervalSince1970),
                            createdAt: (Event) -> Int64) -> ListMerge.EditBase<Event> {
        let gone = Set(lookup.unreachable.map(ListMerge.relayKey))
        let reached = [relays.own, relays.sent].lazy.map { $0.filter { !gone.contains(ListMerge.relayKey($0)) } }.first { !$0.isEmpty }
        return ListMerge.editBase(lookup, held: held, own: reached ?? [], now: now, createdAt: createdAt)
    }

    /// The copy a save goes on: the newest of the one the form opened and the
    /// ones the relays sent, once most of the show's own relays answered
    /// (`base`). nil: it can't be known, so nothing is sent.
    /// `profile` nil: an "as me" show, whose profile is the owner's.
    static func toSave(_ opened: PodcastShowOriginal, relays: Relays, show: ReplaceableLookup<PodcastShowOriginal>,
                       profile: ReplaceableLookup<PodcastShowOriginal.Profile>?,
                       now: Int64 = Int64(Date().timeIntervalSince1970)) -> PodcastShowOriginal? {
        // Relays keep a copy dated ahead over an edit signed now.
        let limit = now + ListMerge.maxSkew
        guard !show.ahead, opened.createdAt < limit,
              case .list(var newest) = base(show, held: opened, relays: relays, now: now, createdAt: { $0.createdAt })
        else { return nil }
        newest.profile = nil
        newest.profileUnread = nil
        guard let profile else { return newest }
        if profile.ahead || (opened.profile?.createdAt ?? 0) >= limit {
            newest.profileUnread = true
            return newest
        }
        switch base(profile, held: opened.profile, relays: relays, now: now, createdAt: { $0.createdAt }) {
        case .list(let p): newest.profile = p
        case .none: break
        case .unknown, .noRelayList:
            // One was seen, but maybe not the newest: try again. None seen: leave it alone.
            guard opened.profile == nil, profile.event == nil else { return nil }
            newest.profileUnread = true
        }
        return newest
    }

    /// The write relays a relay list (10002) names.
    static func writeRelays(_ tags: [[String]]) -> [String] {
        tags.filter { $0.count >= 2 && $0[0] == "r" && ($0.count < 3 || $0[2] != "read") }.map { $0[1] }
    }
}

extension ReplaceableLookup {
    /// The same answer, with its event as another type.
    func map<Other>(_ transform: (Event) -> Other) -> ReplaceableLookup<Other> {
        .init(event: event.map(transform), asked: asked, answered: answered, answeredBy: answeredBy, from: from,
              unreachable: unreachable, ahead: ahead)
    }
}
