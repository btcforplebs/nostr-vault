import Foundation

/// Which group messages fold behind a Reveal button (Logen 2026-12-08). The
/// rule, written out for the Android and web twins in
/// RESEARCH/NV_GROUP_WOT_REVEAL_2026_12_08.md:
///
/// - Judged with `WebGate` on the open account's gate (`FeedService.feedGate`),
///   reach `web`, the same hops as every other surface.
/// - **shown**: your own message (sent from this account, or signed by any of
///   your accounts) and anyone the gate calls `inside`.
/// - **outside**: `outside` or `loose` (hop 3 is rationed on feeds; a chat
///   has no ration, so it folds).
/// - **blocked**: a blocked signer or a muted word, hashtag or thread. Folds
///   with its own label rather than vanishing, so the conversation still
///   reads in order.
/// - A folded message shows none of its words, photos, GIFs or videos, and no
///   avatar (a picture from outside your web), until Reveal. Reveal opens that
///   one message only, for as long as the chat is open.
/// - A reply quoting a folded message quotes it as hidden, not its first line.
enum GroupWebFold {
    enum Fold: String, Equatable, Sendable {
        case shown, outside, blocked
    }

    static func fold(id: String, sender: String, fromMe: Bool, content: String, replyTo: String?,
                     in web: WebGate.Web, me: String, revealed: Set<String>) -> Fold {
        if fromMe || revealed.contains(id) { return .shown }
        let subject = WebGate.Subject(signer: sender, id: id, parentId: replyTo, content: content)
        switch WebGate.judge(subject, in: web, reach: .web, always: me.isEmpty ? [] : [me]) {
        case .inside: return .shown
        case .blocked: return .blocked
        case .outside, .loose: return .outside
        }
    }

    /// "Message from outside your web", "2 photos, video and message from
    /// outside your web", "2 videos from blocked or muted".
    static func label(_ fold: Fold, hasText: Bool, photos: Int, videos: Int) -> String {
        var parts: [String] = []
        if photos > 0 { parts.append(photos == 1 ? "Photo" : "\(photos) photos") }
        if videos > 0 { parts.append(videos == 1 ? "Video" : "\(videos) videos") }
        if hasText || parts.isEmpty { parts.append("Message") }
        let words = parts.enumerated().map { $0.offset == 0 ? $0.element : $0.element.lowercased() }
        let what = words.count == 1 ? words[0]
            : words.dropLast().joined(separator: ", ") + " and " + words[words.count - 1]
        switch fold {
        case .blocked: return "\(what) from someone blocked or muted"
        default: return "\(what) from outside your web"
        }
    }

    /// The reply strip's line for a parent that is still folded.
    static let quoteLine = "Hidden: from outside your web"

    /// A message's one line outside its chat (the Groups inbox row, the
    /// pill, the system alert): its words when `fold` is shown, otherwise the
    /// same label the folded row shows, so nothing folded leaks past Reveal.
    /// Android twin: `GroupWebFold.outsideLine`.
    static func outsideLine(_ fold: Fold, content: String, hasText: Bool, photos: Int, videos: Int) -> String {
        fold == .shown ? content : label(fold, hasText: hasText, photos: photos, videos: videos)
    }
}
