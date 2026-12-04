import Foundation

/// Which replies a feed card shows under it in Threaded View (Popular, Catch
/// Up, Underrated and Global fetch them with
/// `FeedService.loadFeedThreadReplies`). One gate (`WebGate`): blocks, mute
/// words, hashtags and threads, and your web.
///
/// The Everyone shield is Global's alone (Logen 2026-12-04: "only global can
/// show real global"). Every other feed keeps its replies to your web
/// whatever the shield says, as a thread does (`NoteDetailView.replyGate`).
/// Android: `FeedThreadReplies.trustFor`.
enum FeedThreadReplyGate {
    /// Everyone only for the Global feed with the shield on Everyone.
    static func reach(isGlobal: Bool, globalShowsEveryone: Bool) -> WebGate.Reach {
        isGlobal && globalShowsEveryone ? .everyone : .web
    }

    /// Only replies the gate puts inside: one hop out is not enough under a
    /// card (`WebGate.capLoose` drops a hop-3 reply too).
    static func admits(id: String, author: String, content: String, tags: [[String]], parentId: String?,
                       in web: WebGate.Web, reach: WebGate.Reach, always: Set<String>) -> Bool {
        let subject = WebGate.Subject.note(id: id, author: author, content: content, tags: tags, parentId: parentId)
        return WebGate.judge(subject, in: web, reach: reach, always: always) == .inside
    }
}
