import SwiftUI

extension FeedView {
    /// The Relays feed: rows open and act like the main timeline's, but a
    /// quote or reply parent a row asks for is looked up on the picked
    /// relays only (RelaysFeedModel.lookUp), so nothing else is read for it.
    var relaysFeedView: some View {
        var actions = feedActionsValue
        actions.fetchMissingNote = { RelaysFeedModel.shared.lookUp($0) }
        actions.retryMissingNote = { RelaysFeedModel.shared.lookUp($0) }
        return RelaysFeedView { note in
            let row = feedNoteRowContent(
                note: note,
                profile: nostrService.profiles[note.pubkey],
                rowData: rowDataCache[note.id] ?? FeedNoteRowData.resolve(for: note, feedService: feedService, nostrService: nostrService),
                parentIsNext: false
            )
            .onAppear { nostrService.fetchMissingProfiles(for: [note.pubkey]) }
            #if os(iOS)
            row
                .contentShape(Rectangle())
                .onTapGesture { openNoteDetail(note) }
                .environment(\.openNote, openNoteAction)
            #else
            row.onTapGesture { showingNoteId = note.id }
            #endif
        }
        .environment(\.feedActions, actions)
    }
}
