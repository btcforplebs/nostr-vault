import Foundation

/// This device's copy of an account's group rows, so they show at launch
/// before the network answers, plus the joins and leaves made here that the
/// published kind 10009 doesn't have yet. Per account, in UserDefaults
/// (a few short tags; no messages are stored).
struct GroupListStore: Codable, Equatable {
    /// The rows last shown, as 10009 `group` tags.
    var shownTags: [[String]] = []
    /// The last published list read (its `group` entries, as tags).
    var remoteTags: [[String]] = []
    /// Joined here; shown until the published list has them.
    var joinTags: [[String]] = []
    /// Left here; hidden until the published list drops them.
    var leaves: [GroupRef] = []
    /// A published list has been read for this account at least once.
    var remoteRead = false

    var remote: [GroupList10009.Entry] {
        get { GroupList10009.entries(tags: remoteTags, allowLoopbackWS: GroupService.allowLoopback) }
        set {
            remoteTags = GroupList10009.tags(newValue)
            remoteRead = true
            // The list caught up: a join it has, or a leave it dropped, is done.
            let have = Set(newValue.map(\.ref))
            joinTags = GroupList10009.tags(joins.filter { !have.contains($0.ref) })
            leaves = leaves.filter { have.contains($0) }
        }
    }

    var joins: [GroupList10009.Entry] {
        GroupList10009.entries(tags: joinTags, allowLoopbackWS: GroupService.allowLoopback)
    }

    /// What to show: the published list (or, before one was ever read, the
    /// rows last shown) with this device's joins and leaves on top.
    var shown: [GroupList10009.Entry] {
        let base = remoteRead ? remote : GroupList10009.entries(tags: shownTags, allowLoopbackWS: GroupService.allowLoopback)
        return GroupList10009.merged(remote: base, joins: joins, leaves: Set(leaves))
    }

    mutating func joined(_ entry: GroupList10009.Entry) {
        leaves.removeAll { $0 == entry.ref }
        if !joins.contains(where: { $0.ref == entry.ref }) { joinTags += GroupList10009.tags([entry]) }
    }

    mutating func left(_ ref: GroupRef) {
        joinTags = GroupList10009.tags(joins.filter { $0.ref != ref })
        if !leaves.contains(ref) { leaves.append(ref) }
    }

    private static func key(_ account: String) -> String { "groups.list.v1.\(account)" }

    static func load(account: String) -> GroupListStore {
        guard !account.isEmpty, let data = UserDefaults.standard.data(forKey: key(account)),
              let store = try? JSONDecoder().decode(GroupListStore.self, from: data) else { return GroupListStore() }
        return store
    }

    static func save(_ store: GroupListStore, account: String) {
        guard !account.isEmpty, let data = try? JSONEncoder().encode(store) else { return }
        UserDefaults.standard.set(data, forKey: key(account))
    }
}
