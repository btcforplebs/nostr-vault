import Foundation

extension FeedService {
    /// `addNote` for notes that come in one relay frame at a time, such as a
    /// thread page's replies: they are gathered for 0.1 s and added with one
    /// `addNotes`. One at a time, each re-filtered and published the whole
    /// feed, about 20 in a row under the page's slide (RESEARCH
    /// NV_THREADED_TAP_ANIMATION 2026-12-11).
    func addNoteSoon(_ note: FeedNote) {
        AddSoonBuffer.notes.append(note)
        guard !AddSoonBuffer.scheduled else { return }
        AddSoonBuffer.scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            let batch = AddSoonBuffer.notes
            AddSoonBuffer.notes.removeAll()
            AddSoonBuffer.scheduled = false
            self?.addNotes(batch)
        }
    }

    /// Whether a note is in the feed or waiting in `addNoteSoon`'s batch.
    func hasNoteOrPending(id: String) -> Bool {
        findNote(id: id) != nil || AddSoonBuffer.notes.contains { $0.id == id }
    }
}

@MainActor
private enum AddSoonBuffer {
    static var notes: [FeedNote] = []
    static var scheduled = false
}
