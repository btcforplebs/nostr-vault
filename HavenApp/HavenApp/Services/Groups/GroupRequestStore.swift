import Foundation

/// Join requests a closed group's relay took but no admin has acted on yet
/// (Logen 2026-12-04, one-tap join Q2): shown as "Requested · waiting for an
/// admin" rows until the relay adds us (a 9000 or 39002), or Cancel sends a
/// 9022. This device only, per account, in UserDefaults; never in the 10009,
/// because a request isn't membership. Android twin: GroupRequestStore.kt.
struct GroupRequestStore: Codable, Equatable {
    struct Request: Codable, Equatable {
        let ref: GroupRef
        /// When the 9021 went out (seconds): the membership watch reads from a little before.
        let requestedAt: Int
        /// The group's name when asked, for the row before its 39000 loads.
        var name: String?
    }

    /// Oldest first.
    private(set) var requests: [Request] = []

    /// More than this and the oldest go: a row nobody answers isn't kept forever by count.
    static let cap = 50

    var refs: [GroupRef] { requests.map(\.ref) }

    func contains(_ ref: GroupRef) -> Bool { requests.contains { $0.ref == ref } }

    mutating func add(_ ref: GroupRef, at: Int, name: String?) {
        requests.removeAll { $0.ref == ref }
        requests.append(Request(ref: ref, requestedAt: at, name: name))
        if requests.count > Self.cap { requests.removeFirst(requests.count - Self.cap) }
    }

    mutating func remove(_ ref: GroupRef) { requests.removeAll { $0.ref == ref } }

    private static func key(_ account: String) -> String { "groups.requests.v1.\(account)" }

    static func load(account: String) -> GroupRequestStore {
        guard !account.isEmpty, let data = UserDefaults.standard.data(forKey: key(account)),
              let store = try? JSONDecoder().decode(GroupRequestStore.self, from: data) else { return GroupRequestStore() }
        return store
    }

    static func save(_ store: GroupRequestStore, account: String) {
        guard !account.isEmpty, let data = try? JSONEncoder().encode(store) else { return }
        UserDefaults.standard.set(data, forKey: key(account))
    }
}
