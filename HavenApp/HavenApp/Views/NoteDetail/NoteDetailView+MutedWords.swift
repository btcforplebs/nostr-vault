import SwiftUI

/// The thread page's one "Thread contains muted words" row
/// (`MutedThreadFold`). The first post, or any other above the one being
/// read, can hide the rest of the page; else the hidden replies fold under
/// it. Show opens all of it until the page is closed.
extension NoteDetailView {
    /// The posts above the one being read that show, and whether the rest is
    /// behind the row, the post being read included.
    var mutedAbove: (shown: [FeedNote], isFolded: Bool) {
        let parents = dynamicParents
        let gate = replyGate
        guard !showsMuted, !gate.mutes.words.isEmpty else { return (parents, false) }
        let root = feedService.findNote(id: threadRootId) ?? parentNotes.first { $0.id == threadRootId }
        let above = MutedThreadFold.above(parents + [focusedNote], root: root) { MutedWordRows.isWordOnly($0, gate: gate) }
        return above.isFolded ? above : (parents, false)
    }

    /// Takes the place of the post being read and everything under it.
    var mutedPageRow: some View {
        MutedThreadRow { showsMuted = true }
            .padding(.horizontal, 16)
    }
}
