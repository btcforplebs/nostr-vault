import Foundation

/// Who is in a group, judged before you join it (Logen 2026-12-08): how many
/// of its members (39002) are outside your web, and how many are people you
/// blocked or muted. The join screen shows it as a warning line and leaves
/// Join working.
///
/// - Judged with `WebGate` on the open account's gate, reach `web`, the same
///   hops and block list as the chat's Reveal fold (`GroupWebFold`): a member
///   the chat would fold as "outside" counts as outside here, one it would
///   fold as "blocked or muted" counts as blocked.
/// - Your own accounts are never counted.
/// - No count until it is final (Tron #3262): while the follows' web, the
///   mute list or the 39002 is still loading it says "Checking…", since the
///   fail-closed gate would call every hop-2 member outside and nobody
///   blocked. Signed out there is no web: nothing shows.
/// - No member list once the relay answered (it hides it) is `nil`, never
///   "nobody outside".
/// Android twin: data/model/groups/GroupMemberWebCheck.kt; web: GroupPreview.jsx.
enum GroupMemberWebCheck {
    struct Counts: Equatable, Sendable {
        var outside: Int
        var blocked: Int
        var isClear: Bool { outside == 0 && blocked == 0 }
    }

    static func counts(members: [String]?, in web: WebGate.Web, me: String) -> Counts? {
        guard let members else { return nil }
        var counts = Counts(outside: 0, blocked: 0)
        var seen = Set<String>()
        for raw in members {
            let key = raw.lowercased()
            guard !key.isEmpty, seen.insert(key).inserted, key != me.lowercased() else { continue }
            switch WebGate.judge(WebGate.Subject(signer: key), in: web, reach: .web,
                                 always: me.isEmpty ? [] : [me]) {
            case .inside: break
            case .blocked: counts.blocked += 1
            case .outside, .loose: counts.outside += 1
            }
        }
        return counts
    }

    /// "12 members are outside your web · 2 people you blocked or muted are
    /// here". Nil when there is nothing to warn about.
    static func line(_ counts: Counts) -> String? {
        var parts: [String] = []
        if counts.outside > 0 {
            parts.append(counts.outside == 1 ? "1 member is outside your web"
                                             : "\(counts.outside) members are outside your web")
        }
        if counts.blocked > 0 {
            parts.append(counts.blocked == 1 ? "1 person you blocked or muted is here"
                                             : "\(counts.blocked) people you blocked or muted are here")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Shown in place of the counts when the relay hides the member list.
    static let hiddenLine = "Members hidden by the relay, so they can't be checked against your web"

    /// Shown while the web, the mute list or the member list is still loading.
    static let checkingLine = "Checking members against your web…"

    enum Show: Equatable, Sendable {
        case nothing, checking, hidden
        case counts(String)
    }

    /// What the warning shows (web twin `memberWebView`).
    /// - Parameters:
    ///   - membersLoaded: the relay has answered the 39002 request.
    ///   - ready: the follows' web is in (`followsKnown`, and the saved graph
    ///     once there are follows to build it from).
    ///   - blocksLoaded: the account's mute list has settled this launch.
    static func show(signedIn: Bool, members: [String]?, membersLoaded: Bool, ready: Bool,
                     blocksLoaded: Bool, in web: WebGate.Web, me: String) -> Show {
        guard signedIn else { return .nothing }
        guard let members else { return membersLoaded ? .hidden : .checking }
        guard ready, blocksLoaded else { return .checking }
        guard let counts = counts(members: members, in: web, me: me), let line = line(counts) else { return .nothing }
        return .counts(line)
    }

    /// The follows' web is final enough to count against: the follow list is
    /// known, with follows the relay's saved graph has arrived (empty saved
    /// means the gate is still fail-closed to the follows alone), and at depth 3
    /// the open account's links file is in (`TrustedWebMemo.linksReady`; without
    /// it every hop-2 member is `loose`, counted outside — Tron #3269 low 1).
    static func webReady(followsKnown: Bool, follows: Int, savedGraph: Int, linksReady: Bool = true) -> Bool {
        followsKnown && (follows == 0 || (savedGraph > 0 && linksReady))
    }
}
