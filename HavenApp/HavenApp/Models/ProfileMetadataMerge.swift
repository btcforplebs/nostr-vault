import Foundation

/// Builds the kind-0 content an Edit Profile save publishes. A kind 0 replaces
/// the whole profile, so the new content starts from the newest one on the
/// relays and changes only the fields the user edited: lud06, bot and any key
/// the form does not show are kept.
enum ProfileMetadataMerge {
    /// The kind-0 keys the edit form shows.
    static let displayName = "display_name"
    static let name = "name"
    static let about = "about"
    static let picture = "picture"
    static let banner = "banner"
    static let nip05 = "nip05"
    static let lud16 = "lud16"
    static let website = "website"

    /// The JSON object in a kind-0 `content`; empty when there is none or it is
    /// not an object, since such content holds no keys to keep.
    static func parseContent(_ content: String?) -> [String: Any] {
        guard let data = content?.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object
    }

    /// `base` with each form field the user changed applied: `initial` is what
    /// the form showed when opened, `edited` what it holds now (both by kind-0
    /// key). A changed field overwrites its key, or removes it when cleared. An
    /// unchanged field leaves `base` alone, so a newer value on the relays than
    /// the cached one the form showed is not reverted.
    static func merge(base: [String: Any], initial: [String: String], edited: [String: String]) -> [String: Any] {
        var out = base
        for (key, raw) in edited {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if value == (initial[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) { continue }
            if value.isEmpty { out.removeValue(forKey: key) } else { out[key] = value }
        }
        return out
    }

    /// `base` with each field of `missing` it has no value for, or nil when it
    /// has them all and there is nothing to publish. A value already there wins:
    /// a new account's photo must not replace one chosen during its upload.
    static func filling(_ missing: [String: String], into base: [String: Any]) -> [String: Any]? {
        var out = base
        var added = false
        for (key, value) in missing where !value.isEmpty {
            if let held = base[key] as? String, !held.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            out[key] = value
            added = true
        }
        return added ? out : nil
    }

    /// Which copy a new account's second publish builds on, all by created_at:
    /// `found` on the relays, `sent` first by setup, `shown` in the app now.
    enum FillBase: Equatable { case found, sent, none, unknown }

    /// `.unknown` means don't publish: the relays couldn't be read, or the app
    /// shows a newer profile than any copy in hand, which would be wiped.
    static func fillBase(found: Int64?, confirmedNone: Bool, sent: Int64?, shown: Int64?) -> FillBase {
        guard found != nil || confirmedNone else { return .unknown }
        if let shown, shown > max(found ?? 0, sent ?? 0) { return .unknown }
        if let found, found >= (sent ?? 0) { return .found }
        return sent == nil ? .none : .sent
    }

    /// `merged` as kind-0 content, or nil if it cannot be encoded.
    static func encode(_ merged: [String: Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(merged),
              let data = try? JSONSerialization.data(withJSONObject: merged, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// One `NostrService.lookupNewestReplaceable` answer: the newest event, and how
/// many relays were asked and answered (EOSE). No event with every relay
/// answered means there genuinely is none, not that the lookup timed out.
struct ReplaceableLookup<Event> {
    let event: Event?
    let asked: Int
    let answered: Int
    /// The relays that answered.
    var answeredBy: Set<String> = []
    /// The relays that sent `event`.
    var from: Set<String> = []
    /// The relays dialled whose socket failed before it connected
    /// (LookupSocketPool.failedToConnect). ListMerge.followMajority leaves
    /// them out. A relay not dialled (cooling down, pool full) or one that
    /// hit the timeout is not here: it may hold a newer list.
    var unreachable: Set<String> = []
    /// A copy was sent but skipped for being dated `ListMerge.maxSkew` or more
    /// ahead: a list exists, so `event == nil` doesn't mean there is none.
    var ahead = false

    var confirmedNone: Bool { event == nil && !ahead && asked > 0 && answered >= asked }
}

/// Edit Profile publishes a kind 0, which replaces the whole profile of the
/// key that signs it. On a phone with several accounts, a save that ran as
/// whichever account was active when it finished (not the one the form was
/// opened for) put one account's profile over another's. A kind 0 goes out
/// only when the form, the active account and the signed event all name the
/// same pubkey.
enum ProfileSaveGuard {
    /// Before signing: the profile being edited, the account the form was
    /// loaded from, and the account that would sign are one and the same.
    static func maySign(profilePubkey: String, formLoadedFor: String, activePubkey: String) -> Bool {
        let profile = normalized(profilePubkey)
        return !profile.isEmpty
            && profile == normalized(formLoadedFor)
            && profile == normalized(activePubkey)
    }

    /// After signing: the event is a kind 0 signed by the key of the profile
    /// being edited, by an account the form was loaded from.
    static func mayPublish(kind: Int, signedPubkey: String, profilePubkey: String, formLoadedFor: String) -> Bool {
        let profile = normalized(profilePubkey)
        return kind == 0
            && !profile.isEmpty
            && profile == normalized(signedPubkey)
            && profile == normalized(formLoadedFor)
    }

    private static func normalized(_ hex: String) -> String {
        hex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
