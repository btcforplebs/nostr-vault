import Foundation

/// One relay in someone's kind 10002 (NIP-65), for the profile's Relays sheet.
struct PersonRelayRow: Identifiable, Equatable {
    let url: String
    let read: Bool
    let write: Bool
    var id: String { url }

    /// The address without the scheme, as listed.
    var shown: String {
        var s = url
        for scheme in ["wss://", "ws://"] where s.lowercased().hasPrefix(scheme) { s.removeFirst(scheme.count) }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }
}

enum PersonRelayRows {
    /// Rows from a relay list's write and read sides (a relay on both is one
    /// row). Write relays first, in list order: they are where the person
    /// publishes, which is what the sheet is for.
    static func rows(write: [String], read: [String]) -> [PersonRelayRow] {
        func key(_ u: String) -> String {
            var k = u.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            while k.hasSuffix("/") { k.removeLast() }
            return k
        }
        let readKeys = Set(read.map(key))
        var seen = Set<String>()
        var out: [PersonRelayRow] = []
        for url in write where seen.insert(key(url)).inserted {
            out.append(PersonRelayRow(url: url.trimmingCharacters(in: .whitespacesAndNewlines), read: readKeys.contains(key(url)), write: true))
        }
        for url in read where seen.insert(key(url)).inserted {
            out.append(PersonRelayRow(url: url.trimmingCharacters(in: .whitespacesAndNewlines), read: true, write: false))
        }
        return out
    }
}
