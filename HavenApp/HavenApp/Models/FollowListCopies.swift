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
