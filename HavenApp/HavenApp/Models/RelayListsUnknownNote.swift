import Foundation

/// The Relays page when the published lists aren't known (Relays review
/// 11-28, low note). A list is known only when both
/// `RelayDraft.settlingIndexers` answered, so with one of them on Never
/// Connect it never is: the note names that relay instead of saying the
/// list didn't load. Android twin: RelayListsUnknownNote.kt (#3110).
enum RelayListsUnknownNote {
    /// The settling indexers on Never Connect, as hosts.
    static func blockedIndexers(blocked: (String) -> Bool = RelayBlocklist.isBlocked) -> [String] {
        RelayDraft.settlingIndexers.filter(blocked).map(host)
    }

    /// The orange note above Published; nil when both lists are known.
    static func text(relayListKnown: Bool, dmListKnown: Bool, blockedIndexers: [String]) -> String? {
        if relayListKnown && dmListKnown { return nil }
        let lists = [relayListKnown ? nil : "relay list", dmListKnown ? nil : "DM inbox"].compactMap { $0 }
        let both = lists.count > 1
        let keeps = "Edits to \(both ? "them" : "it") are kept on this device and not published."
        guard !blockedIndexers.isEmpty else {
            return "Your \(lists.joined(separator: " and ")) didn't load. \(keeps)"
        }
        let one = blockedIndexers.count == 1
        return "\(blockedIndexers.joined(separator: " and ")) \(one ? "is" : "are") on your Never Connect list, and "
            + "your current \(lists.joined(separator: " or ")) can't be checked without \(one ? "it" : "them"). \(keeps) "
            + "To publish, take \(one ? "it" : "them") off Never Connect."
    }

    /// `wss://purplepag.es/` -> `purplepag.es`.
    static func host(_ url: String) -> String {
        var key = RelayMatrix.key(url)
        if let range = key.range(of: "://") { key = String(key[range.upperBound...]) }
        while key.hasSuffix("/") { key.removeLast() }
        return key
    }
}
