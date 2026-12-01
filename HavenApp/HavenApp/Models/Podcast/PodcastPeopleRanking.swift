import Foundation

/// One person on the "Podcasters to follow" shelf and how many shows they
/// share, sign or host.
struct PodcastPerson: Hashable, Sendable, Identifiable {
    var pubkey: String
    var shows: Int
    var id: String { pubkey }
}

/// Who goes on the Podcasts page's round "Podcasters to follow" shelf.
/// Pure, so the three platforms pin the same cases
/// (RESEARCH/NV_PODCASTS_MUSIC_STYLE_2026_12_01.md §6; web
/// `podcastPeople` in `podcast-people.js`, Android twin by Tao).
enum PodcastPeopleRanking {
    /// One show on the page: who shared it (`people.pubkeys`), its own
    /// Nostr key (nil for RSS) and its hosts (10154 `p` tags).
    struct Show: Hashable, Sendable {
        var sharers: [String]
        var signer: String?
        var hosts: [String] = []
    }

    /// Fewer people than this and the shelf is hidden.
    static let minimum = 2
    static let defaultCap = 20

    /// People and how many distinct shows each shares, signs or hosts.
    /// Keys lowercased; anything that isn't 64 hex is dropped, as are `me`,
    /// `follows` and `blocked`. Most shows first; ties keep first-seen order
    /// (show order, then sharers, signer, hosts). `[]` when fewer than
    /// `minimum` people are left; at most `cap`.
    static func rank(_ shows: [Show], me: String, follows: Set<String>, blocked: Set<String>,
                     cap: Int = defaultCap) -> [PodcastPerson] {
        let skip = Set(([me] + follows + blocked).map { $0.lowercased() })
        var order: [String] = []
        var count: [String: Int] = [:]

        for show in shows {
            var seen = Set<String>()
            for raw in show.sharers + [show.signer].compactMap { $0 } + show.hosts {
                let key = raw.lowercased()
                guard isHexKey(key), !skip.contains(key), seen.insert(key).inserted else { continue }
                if count[key] == nil { order.append(key) }
                count[key, default: 0] += 1
            }
        }

        let people = order.enumerated()
            .sorted { a, b in
                let x = count[a.element]!, y = count[b.element]!
                return x != y ? x > y : a.offset < b.offset
            }
            .map { PodcastPerson(pubkey: $0.element, shows: count[$0.element]!) }
        return people.count < minimum ? [] : Array(people.prefix(cap))
    }

    /// Discovery rows as the helper's input.
    static func shows(_ rows: [PodcastDiscoveryRow]) -> [Show] {
        rows.map { row in
            switch row {
            case .show(let s): return Show(sharers: s.people.pubkeys, signer: s.pubkey, hosts: s.hosts)
            case .feed(let f): return Show(sharers: f.people.pubkeys, signer: nil)
            }
        }
    }

    private static func isHexKey(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
