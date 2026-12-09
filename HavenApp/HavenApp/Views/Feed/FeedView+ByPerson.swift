import SwiftUI

extension FeedView {
    /// By person: the Following feed grouped by author (ByPersonView). Rows
    /// inside a person open and act like the main timeline's.
    var byPersonFeedView: some View {
        ByPersonView(onProfile: { showingProfileKey = IdentifiableString(id: $0) }) { note in
            let row = feedNoteRowContent(
                note: note,
                profile: nostrService.profiles[note.pubkey],
                rowData: rowDataCache[note.id] ?? FeedNoteRowData.resolve(for: note, feedService: feedService, nostrService: nostrService),
                parentIsNext: false
            )
            #if os(iOS)
            row
                .contentShape(Rectangle())
                .onTapGesture { openNoteDetail(note) }
                .environment(\.openNote, openNoteAction)
            #else
            row.onTapGesture { showingNoteId = note.id }
            #endif
        }
    }

    /// True while the Following feed is shown grouped by person.
    var showsByPerson: Bool {
        byPersonOn && feedService.feedMode == .following
    }

    /// A feed picked in the picker: By person is left.
    func selectFeed(_ mode: FeedMode) {
        if byPersonOn {
            byPersonOn = false
            ByPersonStore.shared.openPubkey = nil
        }
        feedService.switchMode(mode)
    }

    /// By person picked: Following's data, grouped. Switches to Following
    /// first when another feed is showing, so the same reads run.
    func selectByPerson() {
        ByPersonStore.shared.openPubkey = nil
        byPersonOn = true
        if feedService.feedMode != .following { feedService.switchMode(.following) }
    }
}
