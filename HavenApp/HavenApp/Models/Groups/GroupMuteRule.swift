import Foundation

/// Per-group notification setting for NIP-29 group chats (Logen 2026-12-07):
/// On, Mentions only, or muted for 1 hour / 8 hours / until turned back on.
/// Kept on this device, per account (`GroupMuteStore`); nothing is signed.
///
/// A quiet group (muted, or Mentions only) raises no alert, pill or
/// open-chat ping (Mentions only still does when you are mentioned) and is
/// left out of the Messages tab / rail / dock dot. Its own row keeps a grey
/// dot and a bell-slash, so you can still see something arrived.
///
/// Pure Foundation so MediaLogicTests can compile and test it directly.
enum GroupMuteRule {
    enum Setting: Equatable {
        case on
        case mentionsOnly
        /// Muted until this Unix time; lapses on its own.
        case until(Int)
        case forever
    }

    /// The five choices the menus offer.
    enum Choice: CaseIterable, Identifiable {
        case on, mentionsOnly, hour, eightHours, forever
        var id: Self { self }

        var title: String {
            switch self {
            case .on: return String(localized: "On")
            case .mentionsOnly: return String(localized: "Mentions only")
            case .hour: return String(localized: "Mute for 1 hour")
            case .eightHours: return String(localized: "Mute for 8 hours")
            case .forever: return String(localized: "Mute until I turn it back on")
            }
        }

        var symbol: String {
            switch self {
            case .on: return "bell"
            case .mentionsOnly: return "at"
            case .hour, .eightHours, .forever: return "bell.slash"
            }
        }
    }

    static func setting(for choice: Choice, now: Int) -> Setting {
        switch choice {
        case .on: return .on
        case .mentionsOnly: return .mentionsOnly
        case .hour: return .until(now + 3600)
        case .eightHours: return .until(now + 8 * 3600)
        case .forever: return .forever
        }
    }

    /// The setting as it stands at `now`: a timed mute that has run out is On.
    static func effective(_ setting: Setting, now: Int) -> Setting {
        if case .until(let end) = setting, now >= end { return .on }
        return setting
    }

    /// Whether a message raises an alert (system notice, pill or ping).
    static func alerts(_ setting: Setting, now: Int, mentionsMe: Bool) -> Bool {
        switch effective(setting, now: now) {
        case .on: return true
        case .mentionsOnly: return mentionsMe
        case .until, .forever: return false
        }
    }

    /// Quiet groups stay out of the Messages tab / rail / dock dot, and
    /// their row dot is grey.
    static func isQuiet(_ setting: Setting, now: Int) -> Bool {
        effective(setting, now: now) != .on
    }

    /// The row icon: bell-slash when muted, @ for Mentions only, none when On.
    static func symbol(_ setting: Setting, now: Int) -> String? {
        switch effective(setting, now: now) {
        case .on: return nil
        case .mentionsOnly: return "at"
        case .until, .forever: return "bell.slash.fill"
        }
    }

    /// True when `content` mentions `me` (`nostr:npub…` / `nostr:nprofile…`,
    /// which is also what the outgoing `p` tags are built from).
    static func mentions(_ content: String, me: String) -> Bool {
        guard !me.isEmpty else { return false }
        let me = me.lowercased()
        return MessageMentions.mentions(in: content).contains { $0.pubkey.lowercased() == me }
    }

    // MARK: Stored form ("mentions", "until:<epoch>", "forever"; On is no entry)

    static func encode(_ setting: Setting) -> String? {
        switch setting {
        case .on: return nil
        case .mentionsOnly: return "mentions"
        case .until(let end): return "until:\(end)"
        case .forever: return "forever"
        }
    }

    static func decode(_ raw: String?) -> Setting {
        switch raw {
        case "mentions": return .mentionsOnly
        case "forever": return .forever
        case let raw? where raw.hasPrefix("until:"):
            return Int(raw.dropFirst("until:".count)).map(Setting.until) ?? .on
        default: return .on
        }
    }
}
