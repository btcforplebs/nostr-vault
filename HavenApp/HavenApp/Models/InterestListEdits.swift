import Foundation

/// Follows and unfollows of topics on their way to the relays. Each shows at
/// once and is saved after the ones before it, on the list they left.
@MainActor
final class InterestListEdits {
    private struct Waiting {
        let id: Int
        let names: [String]
        let followed: Bool
    }

    private var waiting: [Waiting] = []
    private var lastID = 0
    private let queue = ListEditQueue()

    static func applied(_ names: [String], _ followed: Bool, to list: InterestList) -> InterestList {
        names.reduce(list) { $0.setting($1, followed: followed) }
    }

    /// `list` with every change still on its way.
    func shown(on list: InterestList) -> InterestList {
        waiting.reduce(list) { Self.applied($1.names, $1.followed, to: $0) }
    }

    /// Another account's list is on screen now.
    func forget() { waiting = [] }

    /// Saves one change. `newest` fetches the list to build on, nil when it
    /// can't be known; `publish` signs and sends the changed one. `changed`
    /// runs when `shown` may have. False when nothing was published.
    func save(_ names: [String], followed: Bool, changed: @escaping () -> Void,
              newest: @escaping () async -> InterestList?,
              publish: @escaping (_ next: InterestList, _ base: InterestList) async -> Bool) async -> Bool {
        lastID += 1
        let id = lastID
        waiting.append(Waiting(id: id, names: names, followed: followed))
        changed()
        return await queue.run {
            defer {
                self.waiting.removeAll { $0.id == id }
                changed()
            }
            guard let base = await newest() else { return false }
            let next = Self.applied(names, followed, to: base)
            guard next != base else { return true }
            return await publish(next, base)
        }
    }
}
