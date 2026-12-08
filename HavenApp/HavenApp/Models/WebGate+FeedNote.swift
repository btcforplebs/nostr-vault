import Foundation

extension WebGate.Subject {
    /// A feed row for the gate. It covers everything
    /// `FeedFilterEngine.involvesBlocked` and `MuteList.hides(FeedNote)`
    /// checked on their own before the gate:
    /// - An embedded repost (FeedNote swapped in the original) is signed by
    ///   `repostedBy`, and its original author is related.
    /// - A bare repost (empty content, `pubkey` is the reposter) is related to
    ///   the original's author, looked up or taken from its `p` tag.
    /// - A reply is related to its parent's author once that note has loaded.
    ///
    /// - A bare repost is muted by the original's text and tags once it has
    ///   loaded (`noteOf`): judged on its own empty text it always passed,
    ///   and the row then drew the muted original in full.
    ///
    /// - Parameters:
    ///   - authorOf: the author of a referenced event id, or nil when that
    ///     event has not loaded.
    ///   - noteOf: a referenced note, or nil when it has not loaded.
    static func feed(_ note: FeedNote, authorOf: (String) -> String? = { _ in nil },
                     noteOf: (String) -> FeedNote? = { _ in nil }) -> WebGate.Subject {
        var subject = WebGate.Subject.note(
            id: note.id, author: note.pubkey, content: note.content, tags: note.tags,
            parentId: note.parentEventId, repostedBy: note.repostedBy, originalId: note.repostedEventId,
            parentAuthor: note.parentEventId.flatMap(authorOf))
        if note.kind == 6, let originalId = note.repostedEventId,
           let original = authorOf(originalId) ?? note.tags.first(where: { $0.count >= 2 && $0[0] == "p" })?[1],
           !subject.related.contains(original) {
            subject.related.append(original)
        }
        if note.kind == 6, note.content.isEmpty, let originalId = note.repostedEventId,
           let original = noteOf(originalId) {
            subject.content = original.content
            subject.tags = note.tags + original.tags
        }
        return subject
    }
}
