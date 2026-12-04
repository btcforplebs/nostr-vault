import Foundation

/// An article's highlights, likes and comments with blocked people's taken
/// out, before they are counted or drawn, so a blocked person's words and
/// picture never show under an article and their comments are not counted.
///
/// Zap receipts stay: they are signed by the recipient's Lightning provider,
/// not by whoever sent the zap.
enum ArticleBlockFilter {
    static func visibleEvents(_ events: [[String: Any]], blocked: Set<String>) -> [[String: Any]] {
        guard !blocked.isEmpty else { return events }
        return events.filter { event in
            if (event["kind"] as? Int) == ArticleEngagement.zapReceiptKind { return true }
            return !BlockedPeople.isBlocked(event["pubkey"] as? String ?? "", in: blocked)
        }
    }

    /// Comments, replies and highlights the one gate (`WebGate`) keeps out
    /// taken out too: outside your web, or hidden by your mute list. An
    /// article is not Global, so the Everyone shield never opens it (Logen
    /// 2026-12-04). Likes and zaps stay: they only add to counts. The
    /// article's author and you always show.
    static func trustedEvents(_ events: [[String: Any]], gate: WebGate.Web,
                              always: Set<String>) -> [[String: Any]] {
        let words: Set<Int> = [ArticleEngagement.commentKind, ArticleEngagement.noteKind, ArticleEngagement.highlightKind]
        return events.filter { event in
            guard let kind = event["kind"] as? Int, words.contains(kind) else { return true }
            let subject = WebGate.Subject.note(id: event["id"] as? String ?? "",
                                               author: event["pubkey"] as? String ?? "",
                                               content: event["content"] as? String ?? "",
                                               tags: event["tags"] as? [[String]] ?? [])
            return WebGate.judge(subject, in: gate, always: always) == .inside
        }
    }
}
