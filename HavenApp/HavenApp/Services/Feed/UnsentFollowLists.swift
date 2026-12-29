import Foundation
import Combine

/// Each account's follow list that was signed here and no relay took yet, on
/// disk so a relaunch still builds on it and sends it again. One file per
/// account, named after its pubkey, so deleting the account deletes it too
/// (AccountDataSweep).
@MainActor
final class UnsentFollowLists {
    static let shared = UnsentFollowLists()

    /// A list that stopped being unsent: a relay took it or a later one that
    /// has its change, or a newer one from another device replaced it.
    let settled = PassthroughSubject<(id: String, result: UnsentList.SendAgain), Never>()

    private struct Entry: Codable {
        var list: UnsentList
        /// Another device changed the list since: never sent again, and no
        /// edit builds on it. Kept, as this device's vault may still call it
        /// the newest (`isReplaced`).
        var setAside = false
    }

    private var entries: [String: Entry] = [:]
    /// Where the files are; nil: the app's own folder.
    private let directory: URL?
    private let isSigned: (NostrEvent) -> Bool
    /// Lists signed here that a relay took since launch, by id.
    private var takenIds: Set<String> = []
    /// Sends still under way, by list id: how many, and since when.
    private var sends: [String: (count: Int, since: Date)] = [:]

    init(directory: URL? = nil, isSigned: @escaping (NostrEvent) -> Bool = UnsentFollowLists.hasValidSignature) {
        self.directory = directory
        self.isSigned = isSigned
    }

    nonisolated static func hasValidSignature(_ event: NostrEvent) -> Bool {
        guard let json = try? JSONEncoder().encode(event) else { return false }
        return NostrEventVerifier.isValid(json: String(decoding: json, as: UTF8.self))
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

    /// Where `event`, signed here for `owner` since launch, ended up.
    func state(of event: NostrEvent, for owner: String) -> UnsentList.State {
        if takenIds.contains(event.id) { return .sent }
        if let list = list(for: owner), list.carries(event.id) { return .notSent(list) }
        return .replaced
    }

    // MARK: - What the relays said

    /// `id` is about to be sent: until every relay's answer is in, one may
    /// have it, also when the app closes meanwhile.
    func sending(_ id: String, for owner: String) {
        let running = sends[id]?.count ?? 0
        sends[id] = (running + 1, Date())
        update(id, for: owner) { $0.send(overlapping: running > 0) }
    }

    /// No relay said yes to one send of `id`.
    func refused(_ id: String, _ answers: RelayAnswers, for owner: String) {
        let left = ended(id)
        update(id, for: owner) { $0.refused(answers, stillSending: left > 0) }
    }

    /// A relay took `event`. An older list's late yes leaves a newer one
    /// waiting, with only the changes made since.
    func taken(_ event: NostrEvent, for owner: String) {
        ended(event.id)
        guard var entry = entry(owner), !entry.setAside,
              let index = entry.list.parts.firstIndex(where: { $0.id == event.id }) else { return }
        let carried = entry.list.parts[...index].map(\.id)
        takenIds.formUnion(carried)
        if entry.list.event.id == event.id {
            forget(owner)
        } else {
            entry.list.tookEarlier(event)
            write(entry, for: owner)
        }
        for id in carried { settled.send((id, .sent)) }
    }

    /// A relay sent `event` back: if it was signed here, one has it.
    func seen(_ event: NostrEvent?, for owner: String) {
        guard let event, let part = entry(owner)?.list.parts.first(where: { $0.id == event.id }), !part.inDoubt else { return }
        update(event.id, for: owner) { $0.seen() }
    }

    /// Whether a change in `owner`'s unsent list still waits for the relays'
    /// answers. No longer than a minute: a relay may never answer.
    func awaitsAnswer(for owner: String) -> Bool {
        list(for: owner)?.parts.contains { sends[$0.id].map { Date().timeIntervalSince($0.since) < 60 } ?? false } ?? false
    }

    @discardableResult
    private func ended(_ id: String) -> Int {
        guard let send = sends[id] else { return 0 }
        sends[id] = send.count > 1 ? (send.count - 1, send.since) : nil
        return send.count - 1
    }

    private func update(_ id: String, for owner: String, _ change: (inout UnsentList.Part) -> Void) {
        guard var entry = entry(owner), !entry.setAside, entry.list.carries(id) else { return }
        let before = entry.list.parts
        entry.list.update(id, change)
        if entry.list.parts != before { write(entry, for: owner) }
    }

    func setAside(_ list: UnsentList, for owner: String) {
        guard let now = entry(owner)?.list, now.event.id == list.event.id else { return }
        write(Entry(list: now, setAside: true), for: owner)
        for part in now.parts { settled.send((part.id, .replaced)) }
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
        // Damaged but readable, it could miss people and be built on.
        guard isSigned(saved.list.event) else {
            RelayProcessManager.shared.addLog("The saved unsent follow list is damaged, so it isn't used.", level: "ERROR")
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        entries[owner.lowercased()] = saved
        return saved
    }

    private func write(_ entry: Entry, for owner: String) {
        entries[owner.lowercased()] = entry
        guard let url = fileURL(owner) else { return }
        do {
            try JSONEncoder().encode(entry).write(to: url, options: .atomic)
        } catch {
            // Still sent again while the app runs. The file from before would
            // bring back a change made undone since.
            try? FileManager.default.removeItem(at: url)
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
