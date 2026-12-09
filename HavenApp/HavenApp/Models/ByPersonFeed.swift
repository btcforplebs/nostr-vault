import Foundation

/// The By person feed (user feedback 216962cf, Logen fdcf662f): the people
/// you follow who posted, newest activity first, each with how many notes
/// are new since you last opened them here. Built only from the notes the
/// Following feed already holds, so it reads nothing of its own.
/// Android twin: ui/screens/feed/byperson/ByPersonFeed.kt; web: by-person.js.
///
/// Shared rules (same on all three apps):
/// - A row is a followed pubkey (not you) with at least one of its own notes
///   in the Following feed's data. Reposts are left out: a repost is the
///   original author's note, not the follower's.
/// - Rows are sorted by their newest note, newest first.
/// - "New" = notes whose created_at is after that person's last-seen time.
///   Never opened = every note is new.
/// - Opening a person sets last-seen to their newest note's created_at (not
///   the clock), so a late-arriving older note is not hidden as "seen".
/// - Last-seen is stored on this device, per account, per pubkey.
struct ByPersonRow: Identifiable, Equatable {
    let pubkey: String
    let latest: FeedNote
    let newCount: Int
    let totalCount: Int

    var id: String { pubkey }
    var latestAt: Date { latest.createdAt }

    static func == (lhs: ByPersonRow, rhs: ByPersonRow) -> Bool {
        lhs.pubkey == rhs.pubkey && lhs.latest.id == rhs.latest.id
            && lhs.newCount == rhs.newCount && lhs.totalCount == rhs.totalCount
    }
}

enum ByPersonFeed {
    /// Rows for the people in `follows` (minus `me`), newest activity first.
    /// `lastSeen` is unix seconds per pubkey.
    static func rows(notes: [FeedNote], follows: Set<String>, me: String,
                     lastSeen: [String: Int64]) -> [ByPersonRow] {
        var byAuthor: [String: [FeedNote]] = [:]
        for note in notes where note.repostedBy == nil && note.pubkey != me && follows.contains(note.pubkey) {
            byAuthor[note.pubkey, default: []].append(note)
        }
        return byAuthor.compactMap { pubkey, notes -> ByPersonRow? in
            guard let latest = notes.max(by: { $0.createdAt < $1.createdAt }) else { return nil }
            let seen = lastSeen[pubkey] ?? 0
            let newCount = notes.filter { Int64($0.createdAt.timeIntervalSince1970) > seen }.count
            return ByPersonRow(pubkey: pubkey, latest: latest, newCount: newCount, totalCount: notes.count)
        }
        .sorted { a, b in
            a.latestAt != b.latestAt ? a.latestAt > b.latestAt : a.pubkey < b.pubkey
        }
    }

    /// One person's notes from the same data, newest first.
    static func notes(of pubkey: String, in notes: [FeedNote]) -> [FeedNote] {
        notes.filter { $0.pubkey == pubkey && $0.repostedBy == nil }
            .sorted { $0.createdAt > $1.createdAt }
    }

    /// The row's one-line preview: the note's text with whitespace folded,
    /// or what it carries when it has no text.
    static func preview(_ note: FeedNote) -> String {
        let text = note.content.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if !text.isEmpty { return text }
        if !note.mediaURLs.isEmpty { return "Photo or video" }
        if !note.linkURLs.isEmpty { return "Link" }
        return "Note"
    }

    /// The last-seen time after opening a person: their newest note's time,
    /// never earlier than what was stored.
    static func markedSeen(_ pubkey: String, notes: [FeedNote], lastSeen: [String: Int64]) -> [String: Int64] {
        var next = lastSeen
        let newest = notes.filter { $0.pubkey == pubkey && $0.repostedBy == nil }
            .map { Int64($0.createdAt.timeIntervalSince1970) }.max() ?? 0
        next[pubkey] = max(lastSeen[pubkey] ?? 0, newest)
        return next
    }
}

/// Last-seen per pubkey, on this device, one map per account.
struct ByPersonSeenStore {
    static let keyPrefix = "feed.byPerson.seen.v1."
    let defaults: UserDefaults

    func load(account: String) -> [String: Int64] {
        guard !account.isEmpty,
              let raw = defaults.dictionary(forKey: Self.keyPrefix + account) else { return [:] }
        return raw.compactMapValues { ($0 as? NSNumber)?.int64Value }
    }

    func save(_ seen: [String: Int64], account: String) {
        guard !account.isEmpty else { return }
        defaults.set(seen.mapValues { NSNumber(value: $0) }, forKey: Self.keyPrefix + account)
    }
}
