import Foundation
import Combine

/// Each account's follow list that was signed here and no relay took yet, on
/// disk so a relaunch still builds on it and sends it again. One file per
/// account, named after its pubkey, so deleting the account deletes it too
/// (AccountDataSweep).
@MainActor
final class UnsentFollowLists {
    static let shared = UnsentFollowLists()

    /// A list that stopped being unsent: a relay took it, or a newer one
    /// from another device replaced it.
    let settled = PassthroughSubject<(id: String, result: UnsentList.SendAgain), Never>()

    private struct Entry: Codable {
        let list: UnsentList
        /// Another device changed the list since: never sent again, and no
        /// edit builds on it. Kept, as this device's vault may still call it
        /// the newest (`isReplaced`).
        var setAside = false
    }

    private var entries: [String: Entry] = [:]
    /// Where the files are; nil: the app's own folder.
    private let directory: URL?

    init(directory: URL? = nil) {
        self.directory = directory
    }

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
        if let url = fileURL(owner) { try? FileManager.default.removeItem(at: url) }
    }

    private static func belongs(_ list: UnsentList, to owner: String) -> Bool {
        list.event.kind == 3 && !owner.isEmpty && list.event.pubkey.lowercased() == owner.lowercased()
    }

    private func entry(_ owner: String) -> Entry? {
        if let known = entries[owner.lowercased()] { return known }
        guard let url = fileURL(owner), let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode(Entry.self, from: data),
              Self.belongs(saved.list, to: owner) else { return nil }
        entries[owner.lowercased()] = saved
        return saved
    }

    private func write(_ entry: Entry, for owner: String) {
        entries[owner.lowercased()] = entry
        guard let url = fileURL(owner) else { return }
        do {
            try JSONEncoder().encode(entry).write(to: url, options: .atomic)
        } catch {
            // Still sent again while the app runs.
            RelayProcessManager.shared.addLog("The unsent follow list can't be saved, so a relaunch forgets it: \(error.localizedDescription)", level: "ERROR")
        }
    }

    private func fileURL(_ owner: String) -> URL? {
        let hex = owner.lowercased()
        guard hex.count == 64, hex.allSatisfy(\.isHexDigit) else { return nil }
        let name = "unsent_follow_list_\(hex).json"
        if let directory { return directory.appendingPathComponent(name) }
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let folder = support.appendingPathComponent("Haven", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(name)
    }
}
