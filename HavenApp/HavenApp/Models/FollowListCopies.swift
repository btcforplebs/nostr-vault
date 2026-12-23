import Foundation

/// The follow lists kept outside the vault, as versions the List backups
/// screens show and restore like any other: the copies this device saved
/// (FollowingBackupService) and what Scan Relays finds. Both can hold a list
/// the vault never had.
enum FollowListCopies {
    /// The follow list among the lists of List backups.
    static let key = ListHistory.Key(kind: 3, d: "")

    /// The lists to show a row for: the follows always, since copies can be
    /// here while the vault has none or doesn't answer.
    static func keys(_ kept: [ListHistory.Key]) -> [ListHistory.Key] {
        kept.contains(key) ? kept : (kept + [key]).sorted()
    }

    /// One saved copy, as a version of `pubkey`'s list: the account whose
    /// file it came from, so it can't be restored to another. Dated by the
    /// list itself; a copy from before that was recorded, by when it was saved.
    static func version(_ copy: FollowingSnapshot, pubkey: String) -> ListVersion {
        ListVersion(id: "copy-\(copy.id.uuidString)", pubkey: pubkey, kind: 3,
                    createdAt: copy.contactListCreatedAt ?? Int64(copy.capturedAt.timeIntervalSince1970),
                    tags: copy.pTags.isEmpty ? copy.pubkeys.map { ["p", $0] } : copy.pTags,
                    content: copy.contactListContent)
    }

    /// A relay's answer as a version: `pubkey`'s own follow list with someone
    /// on it, else nil. The caller checks the signature.
    static func version(event: [String: Any], pubkey: String) -> ListVersion? {
        guard event["kind"] as? Int == 3, event["pubkey"] as? String == pubkey,
              let id = event["id"] as? String, let createdAt = event["created_at"] as? Int,
              let tags = event["tags"] as? [[String]],
              tags.contains(where: { $0.count >= 2 && $0[0] == "p" }) else { return nil }
        return ListVersion(id: id, pubkey: pubkey, kind: 3, createdAt: Int64(createdAt),
                           tags: tags, content: event["content"] as? String ?? "")
    }

    /// The newest of this device's `copies`, when a restore of `old` would
    /// leave it behind unseen: newer than both `old` and the list the vault
    /// and relays gave (`current`), with other people on it than either. The
    /// feed reads more relays than a restore asks, so it can know a list
    /// they don't.
    static func newerOnDevice(_ copies: [ListVersion], restoring old: ListVersion, current: ListVersion?) -> ListVersion? {
        guard let newest = copies.max(by: { $0.createdAt < $1.createdAt }),
              newest.createdAt > max(old.createdAt, current?.createdAt ?? .min) else { return nil }
        let people = ListShrinkRule.items(newest).filter { $0.hasPrefix("p\u{0}") }
        let same = [old, current].compactMap { $0 }.contains { ListShrinkRule.items($0).filter { $0.hasPrefix("p\u{0}") } == people }
        return same ? nil : newest
    }

    /// Said before the tap for `newerOnDevice`.
    static func newerLine(_ copy: ListVersion, date: (Int64) -> String) -> String {
        "This device has a newer copy of your follows, from \(date(copy.createdAt)): \(ListVersionWording.count(copy)). "
            + "It wasn't found in your vault or on your relays, so the changes below don't count it. A restore replaces that list too; the copy stays under Saved on this device."
    }

    /// Said once restored. Only a list that was found is in the vault.
    static func restoredLine(replacedAList: Bool) -> String {
        replacedAList ? "Restored. Your vault still keeps the list it replaced." : "Restored."
    }

    /// What a finished scan says: how many lists it found, how many of them
    /// the vault keeps already, and whether every relay answered.
    static func scanSummary(found: Int, held: Int, answered: Int, asked: Int) -> String {
        guard asked > 0 else { return "There are no relays to ask." }
        let lists = found == 1 ? "1 follow list" : "\(found) follow lists"
        var text: String
        if found == 0 {
            text = "No follow lists found."
        } else if held == found {
            text = "Found \(lists), already in your vault."
        } else if held > 0 {
            text = "Found \(lists), \(held) already in your vault."
        } else {
            text = "Found \(lists)."
        }
        if answered < asked { text += " \(asked - answered) of \(asked) relays didn't answer." }
        return text
    }
}
