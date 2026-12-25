import Foundation

/// Your group messages no relay has taken yet, kept across an account switch
/// and a restart as a private chat keeps its own: this device only, per
/// account, in UserDefaults (Delete Account sweeps every key naming the
/// account). Each is the signed event as it was, so Try again sends that same
/// one and a relay that did get it answers `duplicate:`.
struct GroupUnsentStore: Codable, Equatable {
    struct Item: Codable, Equatable {
        let id: String
        let ref: GroupRef
        let text: String
        let createdAt: Int
        let tags: [[String]]
        let frame: String
        /// Why it failed; nil if it was still on its way.
        let failure: String?
    }

    /// Newest kept: a pile nobody clears doesn't grow the settings forever.
    static let cap = 50
    static let interrupted = "It was interrupted before the group's relay answered."

    private(set) var items: [Item]

    init(_ items: [Item] = []) {
        self.items = Array(items.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }.suffix(Self.cap))
    }

    private static let prefix = "groups.unsent.v1."
    private static func key(_ account: String) -> String { prefix + account }

    /// Every account's, for a Factory Reset.
    static func forgetAll(in defaults: UserDefaults = .standard) {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) { defaults.removeObject(forKey: key) }
    }

    static func load(account: String, from defaults: UserDefaults = .standard) -> GroupUnsentStore {
        guard !account.isEmpty, let data = defaults.data(forKey: key(account)),
              let store = try? JSONDecoder().decode(GroupUnsentStore.self, from: data) else { return GroupUnsentStore() }
        return store
    }

    static func save(_ store: GroupUnsentStore, account: String, to defaults: UserDefaults = .standard) {
        guard !account.isEmpty else { return }
        guard !store.items.isEmpty, let data = try? JSONEncoder().encode(store) else {
            return defaults.removeObject(forKey: key(account))
        }
        defaults.set(data, forKey: key(account))
    }
}
