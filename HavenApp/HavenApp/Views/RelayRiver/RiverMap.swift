import Foundation

/// What the relay river shows, worked out from what this device already
/// knows: the account's relay lists, its follows' published relay lists, its
/// own devices and its group relays. Nothing here asks a relay anything, and
/// nothing is made up: a relay no one lists is not on the river.
/// Pure, so `MediaLogicTests` checks it.
struct RiverMap: Equatable {
    /// A relay notes come in from, at the top.
    struct Source: Equatable, Identifiable {
        let id: String
        let name: String
        /// The follows who post there, by their published lists.
        let people: [String]
        /// This device reads it now: one of the account's read relays, or
        /// picked for follows who post there (`FeedOutboxPlan`).
        let reading: Bool
        /// The account's direct messages arrive there.
        let messages: Bool
        /// The account posts there too: it is also an `Outlet`.
        var postsHere = false
        /// In one of the account's own three lists, not only read for follows.
        var mine = false
        var actions: [RiverAction] { mine ? RiverAction.yours : RiverAction.theirs }
        /// It has a stream; the rest are the faint dots around the river.
        var flows: Bool { reading || messages }
    }

    /// A relay the account's posts go out to, at the bottom.
    struct Outlet: Equatable, Identifiable {
        let id: String
        let name: String
        /// The follows who read there, by their published lists.
        let people: [String]
        /// This device reads it too: it is also a `Source` with a stream.
        let readsHere: Bool
    }

    /// A relay the account has groups on: one of the row on top of Messages.
    struct GroupRelay: Equatable, Identifiable {
        struct Group: Equatable, Identifiable {
            let id: String
            let name: String
            /// nil until the relay says who is in it (it may hide that).
            let people: Int?
            /// Its chat in Messages.
            var ref: GroupRef?
        }

        let id: String
        let name: String
        let host: String
        /// The account's groups there, in Messages' order. None while it only waits to be let in.
        let groups: [Group]
        /// Everyone in them, each counted once.
        let people: [String]

        init(id: String, name: String, host: String, groups: [Group], people: [String]) {
            (self.id, self.name, self.host, self.groups, self.people) = (id, name, host, groups, people)
        }

        /// `members` is who is in a group, nil while unknown; `shown` is Clean mode.
        init(_ relay: MessagesRelay, members: (GroupRef) -> [String]?, shown: (String) -> String = { $0 }) {
            var everyone = Set<String>()
            let groups = relay.chats.map { chat in
                let people = members(chat.ref).map(Set.init)
                everyone.formUnion(people ?? [])
                return Group(id: chat.id, name: shown(chat.name), people: people?.count, ref: chat.ref)
            }
            self.init(id: relay.url, name: shown(relay.name), host: GroupRef(relayURL: relay.url, groupId: "").host,
                      groups: groups, people: everyone.sorted())
        }
    }

    struct Device: Equatable, Identifiable {
        let id: String
        let name: String
        let icon: String
        /// "Connected", "Last seen 2 h ago", in Vault Mesh's words.
        let status: String
        let inReach: Bool
    }

    var sources: [Source] = []
    var outlets: [Outlet] = []
    /// In the order of the row on top of Messages.
    var groupRelays: [GroupRelay] = []
    /// This device first; the rest are the account's own paired devices.
    var devices: [Device] = []
    /// Relays the follows post to in all, drawn or not.
    var relaysKnown = 0

    /// Most relays drawn at the top. Past it the least used go undrawn.
    static let maxSources = 160

    struct Lists {
        var read: [String] = []
        var write: [String] = []
        var messages: [String] = []
        /// Extra relays the feed reads for follows (`FeedService.outboxPlan`).
        var planned: [String] = []
        var blocked: [String] = []
        /// The account's own Vaults: they are devices here, not relays.
        var own: [String] = []
    }

    /// The two ends of the river. `posts` and `reads` are each person's
    /// published write and read relays.
    static func ends(_ lists: Lists, follows: [String], posts: [String: [String]],
                     reads: [String: [String]]) -> (sources: [Source], outlets: [Outlet], known: Int) {
        let own = Set(lists.own.map(key))
        func usable(_ urls: [String]) -> [String] {
            var seen = Set<String>()
            return urls.map(key).filter {
                !$0.isEmpty && !own.contains($0) && !isThisDevice($0)
                    && !RelayBlocklist.isBlocked($0, in: lists.blocked) && seen.insert($0).inserted
            }
        }
        let read = Set(usable(lists.read + lists.planned)), messages = Set(usable(lists.messages))
        let write = usable(lists.write), writeSet = Set(write)
        let mine = Set(usable(lists.read)).union(writeSet).union(messages)
        let writers = people(follows, posts), readers = people(follows, reads)

        let keys = Set(usable(writers.keys.filter(RelayMatrix.isPublicRelay))).union(read).union(messages)
        let all = keys.map {
            Source(id: $0, name: RelayMatrix.label($0), people: writers[$0] ?? [], reading: read.contains($0),
                   messages: messages.contains($0), postsHere: writeSet.contains($0),
                   mine: mine.contains($0))
        }.sorted {
            if $0.flows != $1.flows { return $0.flows }
            return $0.people.count != $1.people.count ? $0.people.count > $1.people.count : $0.id < $1.id
        }
        // Everything read is drawn, however long the list.
        let shown = max(maxSources, all.prefix { $0.flows }.count)
        let outlets = write.map {
            Outlet(id: $0, name: RelayMatrix.label($0), people: readers[$0] ?? [], readsHere: read.contains($0))
        }
        return (Array(all.prefix(shown)), outlets, all.count)
    }

    /// Relay → the follows who list it, sorted, each counted once.
    private static func people(_ follows: [String], _ lists: [String: [String]]) -> [String: [String]] {
        var out: [String: [String]] = [:]
        for person in Set(follows).sorted() {
            for relay in Set((lists[person] ?? []).map(key)) { out[relay, default: []].append(person) }
        }
        return out
    }

    /// One spelling per relay, with a Vault's `?pulled=1` mark dropped.
    static func key(_ url: String) -> String {
        RelayMatrix.key(url.components(separatedBy: "?").first ?? url)
    }

    /// The app's own relay on this device.
    private static func isThisDevice(_ key: String) -> Bool {
        let host = URL(string: key)?.host ?? ""
        return host == "localhost" || host == "::1" || host.hasPrefix("127.")
    }

    // MARK: Words

    /// The middle's name, in Logen's words, on the two lines the shape has room for.
    static let middleLines = ["My vault's relay", "and mesh devices"]
    static let middle = middleLines.joined(separator: " ")

    static func count(_ n: Int, _ one: String, _ many: String) -> String { "\(n.formatted()) \(n == 1 ? one : many)" }

    static func line(_ s: Source) -> String {
        var parts: [String] = []
        if !s.people.isEmpty { parts.append(count(s.people.count, "person you follow posts here", "people you follow post here")) }
        if s.messages { parts.append("your messages arrive here") }
        if s.postsHere { parts.append("you post here too") }
        if parts.isEmpty { parts.append("you read from here") }
        return sentence(parts)
    }

    static func line(_ o: Outlet) -> String {
        var parts = [o.readsHere ? "You read and post here" : "You post here"]
        if !o.people.isEmpty { parts.append(count(o.people.count, "person you follow reads here", "people you follow read here")) }
        return sentence(parts)
    }

    static func line(_ g: GroupRelay) -> String {
        let at = g.name == g.host ? "" : " on \(g.host)"
        return g.groups.isEmpty ? "Waiting to join a group\(at)" : count(g.groups.count, "group", "groups") + at
    }

    private static func sentence(_ parts: [String]) -> String {
        parts.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: ". ")
    }

    var summary: String {
        [Self.count(sources.filter(\.flows).count, "relay flows in", "relays flow in"),
         Self.count(devices.count, "device", "devices"), Self.count(groupRelays.count, "group relay", "group relays"),
         "your posts go out to " + Self.count(outlets.count, "relay", "relays")].joined(separator: ", ")
    }
}
