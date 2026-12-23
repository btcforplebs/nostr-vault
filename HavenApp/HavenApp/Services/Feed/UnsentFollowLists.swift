import Foundation
import Combine

/// Each account's follow list that was signed here and no relay took yet: the
/// next edit builds on it.
@MainActor
final class UnsentFollowLists {
    static let shared = UnsentFollowLists()

    /// A list that stopped being unsent: a relay took it, or a newer one
    /// from another device replaced it.
    let settled = PassthroughSubject<(id: String, result: UnsentList.SendAgain), Never>()

    private struct Entry {
        let list: UnsentList
        /// Another device changed the list since: never sent again, and no
        /// edit builds on it. Kept, as this device's vault may still call it
        /// the newest (`isReplaced`).
        var setAside = false
    }

    private var entries: [String: Entry] = [:]

    func list(for owner: String) -> UnsentList? {
        entry(owner).flatMap { $0.setAside ? nil : $0.list }
    }

    /// The last one, set aside or not.
    func last(for owner: String) -> UnsentList? { entry(owner)?.list }

    /// Whether `event` is `owner`'s unsent list and another device's, `newest`
    /// or one seen earlier, replaced it.
    func isReplaced(_ event: NostrEvent?, by newest: NostrEvent?, for owner: String) -> Bool {
        guard let event, let entry = entry(owner), entry.list.event.id == event.id else { return false }
        return entry.setAside || entry.list.isReplaced(by: newest)
    }

    /// Remembers `list` in place of any older one. False when it isn't
    /// `owner`'s own follow list.
    @discardableResult
    func save(_ list: UnsentList, for owner: String) -> Bool {
        guard Self.belongs(list, to: owner) else { return false }
        write(Entry(list: list), for: owner)
        return true
    }

    /// A relay took `id`. An older list's late yes leaves a newer one waiting.
    func taken(_ id: String, for owner: String) {
        guard entry(owner)?.list.event.id == id else { return }
        forget(owner)
        settled.send((id, .sent))
    }

    func setAside(_ list: UnsentList, for owner: String) {
        guard entry(owner)?.list.event.id == list.event.id else { return }
        write(Entry(list: list, setAside: true), for: owner)
        settled.send((list.event.id, .replaced))
    }

    func forget(_ owner: String) {
        entries[owner.lowercased()] = nil
    }

    private static func belongs(_ list: UnsentList, to owner: String) -> Bool {
        list.event.kind == 3 && !owner.isEmpty && list.event.pubkey.lowercased() == owner.lowercased()
    }

    private func entry(_ owner: String) -> Entry? { entries[owner.lowercased()] }

    private func write(_ entry: Entry, for owner: String) { entries[owner.lowercased()] = entry }
}
