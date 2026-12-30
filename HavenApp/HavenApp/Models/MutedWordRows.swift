import Foundation

/// A note hidden only by a muted word stays in the feed as a slim
/// "Hidden: muted word" row with a Show button; in a thread, one row stands
/// for all of them (`MutedThreadFold`) (Logen 12-13: "I need an
/// unhide if it's just a muted word. If it's a muted person, it stays muted
/// or hidden"). A muted person, thread or hashtag still hides the note
/// completely, even when it also matches a word. Same rule as Android
/// `MutedWordRows.kt` and web `muted-word-rows.js`.
///
/// The feed filter judges notes with the words left out of the gate
/// (`gateKeepingWordRows`), then `wordMutedIds` names the rows the full gate
/// would have hidden: by then nothing but a word can be the reason.
enum MutedWordRows {
    /// The gate with muted words set aside. People (public blocks and the
    /// mute list's private people), threads and hashtags still block.
    static func gateKeepingWordRows(_ gate: WebGate.Web) -> WebGate.Web {
        guard !gate.mutes.words.isEmpty else { return gate }
        var kept = gate
        kept.mutes.words = []
        return kept
    }

    /// Of `notes` (already through `gateKeepingWordRows`), the ids the full
    /// gate hides: hidden by a muted word alone. A bare repost is judged by
    /// its original's text, as the gate judges it (`noteOf`).
    static func wordMutedIds(_ notes: [FeedNote], gate: WebGate.Web,
                             authorOf: (String) -> String? = { _ in nil },
                             noteOf: (String) -> FeedNote? = { _ in nil }) -> Set<String> {
        guard !gate.mutes.words.isEmpty else { return [] }
        var ids = Set<String>()
        for note in notes where WebGate.isBlocked(.feed(note, authorOf: authorOf, noteOf: noteOf), in: gate) {
            ids.insert(note.id)
        }
        return ids
    }

    /// Whether a muted word alone hides the note: the full gate does, the one
    /// with the words left out doesn't. False for a muted person's note.
    static func isWordOnly(_ note: FeedNote, gate: WebGate.Web, authorOf: (String) -> String? = { _ in nil }) -> Bool {
        guard !gate.mutes.words.isEmpty else { return false }
        let subject = WebGate.Subject.feed(note, authorOf: authorOf)
        return WebGate.isBlocked(subject, in: gate) && !WebGate.isBlocked(subject, in: gateKeepingWordRows(gate))
    }

    /// What threaded grouping leaves out (`FeedThreadGrouping.groupFeed`'s
    /// `hides`): what a muted thread or hashtag hides. A note hidden by words
    /// alone stays in its thread, folded (`MutedThreadFold`).
    static func groupingHides(_ note: FeedNote, mutes: MuteList) -> Bool {
        mutes.hidesNotes && hidesBeyondWords(note, mutes: mutes)
    }

    /// A post in a conversation the mute list hides by words alone. People
    /// are not checked here: the caller has taken their posts out.
    static func hiddenByWordsOnly(_ note: FeedNote, mutes: MuteList) -> Bool {
        guard !mutes.words.isEmpty, !hidesBeyondWords(note, mutes: mutes) else { return false }
        return MutedWordMemo.shared.containsAny(note.content, words: mutes.words, id: note.id)
    }

    private static func hidesBeyondWords(_ note: FeedNote, mutes: MuteList) -> Bool {
        if mutes.hidesBeyondWords(id: note.id, tags: note.tags, parentId: note.parentEventId) { return true }
        if let original = note.repostedEventId, mutes.threads.contains(original.lowercased()) { return true }
        return false
    }
}
