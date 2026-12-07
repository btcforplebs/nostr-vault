import Foundation

/// Where a tapped notification lands on the Vault tab's "Vault" list: its own
/// line (a reply, mention, quote or zap with words) or the folded line for the
/// post a like, repost or zap is about, outlined and marked seen, with the post
/// one more tap away (Logen 2026-12-07). With no such line the tap keeps the
/// Notes / Likes / Zaps landing it had before.
///
/// Pure Foundation so MediaLogicTests can compile and test it directly.
enum VaultActivityFocus {
    /// How long the Vault list is searched for the line before the tap falls
    /// back to Notes / Likes / Zaps: 16 looks 250 ms apart, about 4 s, for an
    /// event still arriving or a list still rebuilding on its debounce.
    static let lineWaitTries = 16

    /// The notification types whose tap opens their Vault line. DMs, follows
    /// and groups keep their own routes.
    static func opensVaultLine(type: String) -> Bool {
        ["mention", "reply", "quote", "repost", "reaction", "zap"].contains(type)
    }

    /// The id of the line for the notifying event `eventId`: its own line, else
    /// the `type`'s folded line on one of `targetIds`. Nil when the list has none.
    static func lineId(in lines: [VaultActivity], type: String, eventId: String,
                       targetIds: [String]) -> String? {
        if lines.contains(where: { $0.id == eventId }) { return eventId }
        guard let kind = foldKind(type) else { return nil }
        for target in targetIds {
            let id = VaultActivity.foldId(kind, target: target)
            if lines.contains(where: { $0.id == id }) { return id }
        }
        return nil
    }

    /// The post a like, repost or zap is about, from the copy the notification
    /// carried: the post itself when it came along, else the event's `e` tag.
    static func targetId(type: String, carried: [AnyHashable: Any]) -> String? {
        guard NotificationNote.opensTarget(type: type) else { return nil }
        if let target = (carried[NotificationNote.targetKey] as? String).flatMap(NotificationNote.decode) {
            return target.id
        }
        guard let event = (carried[NotificationNote.eventKey] as? String).flatMap(NotificationNote.decode) else {
            return nil
        }
        return NotificationNote.targetId(type: type, tags: event.tags)
    }

    /// Who the notifying event is from, when the notification carried it.
    static func author(carried: [AnyHashable: Any]) -> String? {
        (carried[NotificationNote.eventKey] as? String).flatMap(NotificationNote.decode)?.pubkey
    }

    /// A line is new when it is newer than the last visit and was not landed
    /// on since: a tap marks its own line seen and leaves the others new.
    static func isUnread(createdAt: Int64, since: Int64, lineId: String, seen: Set<String>) -> Bool {
        createdAt > since && !seen.contains(lineId)
    }

    private static func foldKind(_ type: String) -> VaultActivity.Kind? {
        switch type {
        case "reaction": return .reaction
        case "repost": return .repost
        case "zap": return .zap
        default: return nil
        }
    }
}
