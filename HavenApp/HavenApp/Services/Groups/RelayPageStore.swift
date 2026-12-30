import Foundation

/// What this device knows about group relays: each one's info page, for its
/// name and picture in "Your group relays", and the services its page found
/// (`RelayPageChecks`), good for a day. UserDefaults; nothing is asked here.
@MainActor
final class RelayPageStore: ObservableObject {
    static let shared = RelayPageStore()

    struct Entry: Codable, Equatable {
        var info: RelayPageInfo
        /// Every service that answered yes, and when they were asked.
        var answer: RelayPageAnswer?
        var checkedAt: Date?
        /// When it was last read or shown, so the oldest goes first.
        var usedAt: Date
    }

    static let keptFor: TimeInterval = 24 * 60 * 60
    static let cap = 40
    private static let key = "groups.relayPages.v1"

    @Published private(set) var entries: [String: Entry]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        entries = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    func info(_ relayURL: String) -> RelayPageInfo? { entries[relayURL]?.info }

    /// Its info page as read within the last day.
    func recentInfo(_ relayURL: String, now: Date = Date()) -> RelayPageInfo? {
        guard let entry = entries[relayURL], now.timeIntervalSince(entry.usedAt) < Self.keptFor else { return nil }
        return entry.info
    }

    /// The relay's own name, or its host.
    func name(_ relayURL: String) -> String {
        if let name = entries[relayURL]?.info.name, !name.isEmpty { return name }
        return GroupRef(relayURL: relayURL, groupId: "").host
    }

    /// The services found within the last day.
    func answer(_ relayURL: String, now: Date = Date()) -> RelayPageAnswer? {
        guard let entry = entries[relayURL], let at = entry.checkedAt,
              (0..<Self.keptFor).contains(now.timeIntervalSince(at)) else { return nil }
        return entry.answer
    }

    /// The relay's info page came in, from its group socket or its page.
    func remember(_ info: RelayPageInfo, for relayURL: String, now: Date = Date()) {
        if let known = entries[relayURL], known.info == info, now.timeIntervalSince(known.usedAt) < Self.keptFor { return }
        var entry = entries[relayURL] ?? Entry(info: info, usedAt: now)
        entry.info = info
        entry.usedAt = now
        save(entry, relayURL)
    }

    func keep(_ answer: RelayPageAnswer, for relayURL: String, now: Date = Date()) {
        guard var entry = entries[relayURL] else { return }
        entry.answer = answer
        entry.checkedAt = now
        entry.usedAt = now
        save(entry, relayURL)
    }

    private func save(_ entry: Entry, _ relayURL: String) {
        var next = entries
        next[relayURL] = entry
        for old in next.sorted(by: { $0.value.usedAt > $1.value.usedAt }).dropFirst(Self.cap) { next[old.key] = nil }
        entries = next
        if let data = try? JSONEncoder().encode(next) { defaults.set(data, forKey: Self.key) }
    }

    /// Factory Reset: a relay's info names its owner, who can be one of your accounts.
    func forgetForReset() {
        entries = [:]
        defaults.removeObject(forKey: Self.key)
    }
}
