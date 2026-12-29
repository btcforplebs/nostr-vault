import Foundation

/// The Relays feed's relay set: which relays it reads, and where a post
/// started from it goes (docs: RESEARCH NV_RELAYS_FEED_PLAN §2b-2c).
///
/// Per device and per account, never synced: it lives in UserDefaults
/// (`feed.relays.v1`), not in the config that Copy Settings moves between
/// devices, and nothing goes into kind 10002, 30078 or the rail layout.
///
/// Pure Foundation so MediaLogicTests can test it.
/// Android twin: data/RelaysFeedPrefs.kt. Web twin: net/relays-feed.js.
struct RelaysFeedSelection: Codable, Equatable {
    /// Relays the feed reads, in the order they were picked.
    var selected: [String] = []
    /// Relays pasted on this device, picked or not, kept until forgotten.
    var extra: [String] = []

    /// More sockets than this is not a feed, it is a scan (§2b).
    static let maxSelected = 10
    static let defaultsKey = "feed.relays.v1"

    var isEmpty: Bool { selected.isEmpty }

    /// Picks or unpicks `url`. Returns false when picking would pass the cap.
    @discardableResult
    mutating func toggle(_ url: String) -> Bool {
        if let i = selected.firstIndex(of: url) {
            selected.remove(at: i)
            return true
        }
        guard selected.count < Self.maxSelected else { return false }
        selected.append(url)
        return true
    }

    /// Adds a pasted relay to Other relays and picks it when there is room.
    /// Returns the clean URL, or nil when `input` isn't a relay address.
    mutating func addPasted(_ input: String) -> String? {
        guard let url = Self.normalise(input) else { return nil }
        if !extra.contains(url) { extra.append(url) }
        if !selected.contains(url), selected.count < Self.maxSelected { selected.append(url) }
        return url
    }

    /// Forgets a pasted relay (and unpicks it).
    mutating func forget(_ url: String) {
        extra.removeAll { $0 == url }
        selected.removeAll { $0 == url }
    }

    /// "Other relays": pasted ones, plus picked ones that are no longer in
    /// the account's relay list. The user picked those, so they stay (§2c).
    func otherRelays(ownList: [String]) -> [String] {
        var out: [String] = []
        for url in extra + selected where !ownList.contains(url) && !out.contains(url) { out.append(url) }
        return out
    }

    // MARK: Addresses

    /// A typed or pasted relay address, cleaned, or nil when it isn't one.
    /// Adds `wss://` when there is no scheme; lower-cases the host; drops a
    /// trailing `/`, query and fragment. `wss://` to a public host only, the
    /// same rule as other people's relays (`PublicRelayPolicy`), except that
    /// this device and `.local` names may be read (`ws://` or `wss://`): the
    /// user typed them, so a relay on their own network is allowed.
    static func normalise(_ input: String) -> String? {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.contains(where: \.isWhitespace) else { return nil }
        if !s.contains("://") { s = "wss://" + s }
        guard var parts = URLComponents(string: s),
              let scheme = parts.scheme?.lowercased(), scheme == "wss" || scheme == "ws",
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil else { return nil }
        let cleanHost = PublicRelayPolicy.normalizedHost(host)
        let local = PublicRelayPolicy.isLoopback(cleanHost) || cleanHost.hasSuffix(".local")
        parts.scheme = scheme
        parts.host = host.lowercased()
        parts.query = nil
        parts.fragment = nil
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        guard let url = parts.string else { return nil }
        if local { return url }
        return scheme == "wss" && PublicRelayPolicy.allows(url) ? url : nil
    }

    /// The account's own relays (NIP-65 read and write, in list order) as
    /// the picker's "Your relays": public ones only, no repeats. The local
    /// relay, a Vault inbox or a mesh address isn't a public relay to read.
    static func ownRelays(read: [String], write: [String]) -> [(url: String, read: Bool, write: Bool)] {
        var order: [String] = []
        var roles: [String: (Bool, Bool)] = [:]
        for (list, isRead) in [(read, true), (write, false)] {
            for raw in list {
                guard let url = SpaceLayout.normaliseRelay(raw), PublicRelayPolicy.allows(url),
                      url.lowercased().hasPrefix("wss://") else { continue }
                if roles[url] == nil { order.append(url) }
                var r = roles[url] ?? (false, false)
                if isRead { r.0 = true } else { r.1 = true }
                roles[url] = r
            }
        }
        return order.map { (url: $0, read: roles[$0]!.0, write: roles[$0]!.1) }
    }

    /// Host for a chip or a row: `wss://relay.primal.net` → `relay.primal.net`;
    /// a port or path stays (`127.0.0.1:7777`, `relay.example.com/inbox`),
    /// since two relays may share a host.
    static func host(_ url: String) -> String {
        guard let parts = URLComponents(string: url), let host = parts.host else { return url }
        return host + (parts.port.map { ":\($0)" } ?? "") + parts.path
    }

    /// The top-bar chip: one host, or "3 relays".
    static func chipTitle(_ selected: [String]) -> String {
        switch selected.count {
        case 0: return "Pick relays"
        case 1: return host(selected[0])
        default: return "\(selected.count) relays"
        }
    }
}

/// Every account's selection on this device, keyed by hex pubkey (§2c):
/// switching accounts never mixes one account's relays into another's.
struct RelaysFeedSelections: Codable, Equatable {
    var byAccount: [String: RelaysFeedSelection] = [:]

    func selection(for account: String) -> RelaysFeedSelection {
        byAccount[account.lowercased()] ?? RelaysFeedSelection()
    }

    mutating func set(_ selection: RelaysFeedSelection, for account: String) {
        guard !account.isEmpty else { return }
        byAccount[account.lowercased()] = selection
    }

    /// Reads the saved JSON; anything unreadable is an empty set, and
    /// relays that no longer pass `normalise` drop out.
    static func decode(_ data: Data?) -> RelaysFeedSelections {
        guard let data, let raw = try? JSONDecoder().decode([String: RelaysFeedSelection].self, from: data) else {
            return RelaysFeedSelections()
        }
        var out = RelaysFeedSelections()
        for (account, sel) in raw {
            var clean = RelaysFeedSelection()
            for url in sel.extra { if let u = RelaysFeedSelection.normalise(url), !clean.extra.contains(u) { clean.extra.append(u) } }
            for url in sel.selected {
                if let u = RelaysFeedSelection.normalise(url), !clean.selected.contains(u),
                   clean.selected.count < RelaysFeedSelection.maxSelected { clean.selected.append(u) }
            }
            out.byAccount[account.lowercased()] = clean
        }
        return out
    }

    func encoded() -> Data {
        (try? JSONEncoder().encode(byAccount)) ?? Data("{}".utf8)
    }
}

/// Where a new note goes. A post started from the Relays feed carries the
/// relay set it was started with and goes to exactly those relays: no
/// local relay, Vault, inbox or Blastr copy (§2e, §2f Q3). Everything else
/// keeps the normal fan-out.
enum PostRoute: Equatable {
    case normal
    case only([String])

    /// An empty set is `.only([])`, which no relay takes: a Relays-feed
    /// post never falls back to the normal fan-out.
    static func decide(targetRelays: [String]?) -> PostRoute {
        guard let targetRelays else { return .normal }
        return .only(targetRelays)
    }
}

/// When a feed that asks relays for older pages has reached the end.
struct FeedPageEnd: Equatable {
    /// Pages in a row where some relay was silent and the others had nothing new.
    private(set) var quietPages = 0
    private(set) var reached = false
    static let maxQuietPages = 3

    /// A page is over: `added` new posts, `answered` of the `asked` relays
    /// finished. Nothing new counts as the end only when every relay said so.
    /// With no answer at all (offline) the next scroll simply asks again.
    mutating func pageDone(added: Int, answered: Int, asked: Int) {
        if added > 0 { quietPages = 0; return }
        guard answered > 0 || asked == 0 else { return }
        quietPages += 1
        reached = answered >= asked || quietPages >= Self.maxQuietPages
    }

    /// Whether to fetch another page unasked: the Web of Trust hid nearly all
    /// of what came, so there is too little on screen to scroll for more.
    static func needsMore(shown: Int, received: Int, screened: Bool, limit: Int) -> Bool {
        screened && shown < 10 && received > 0 && received < limit
    }
}
