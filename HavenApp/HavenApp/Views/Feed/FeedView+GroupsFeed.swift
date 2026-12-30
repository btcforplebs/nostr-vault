import SwiftUI

extension FeedView {
    /// The Groups feed: rows and pictures as in the other feeds, but a quote
    /// or reply parent a row asks for is looked up on the chosen relay only
    /// (`GroupsFeedModel.lookUp`).
    var groupsFeedView: some View {
        var actions = feedActionsValue
        actions.fetchMissingNote = { GroupsFeedModel.shared.lookUp($0) }
        actions.hidesMissingParents = true
        actions.retryMissingNote = { GroupsFeedModel.shared.lookUp($0) }
        return GroupsFeedView(isAtTop: isAtTop) { note in
            groupsFeedRow(note)
        } grid: { notes in
            groupsFeedGrid(notes)
        } trustItems: {
            trustScopeMenuItems
        } showEveryone: {
            requestEveryone()
        }
        .environment(\.feedActions, actions)
    }

    /// Where a post started here goes; nil with no relay to read, which posts as usual.
    var groupsFeedTargets: [String]? {
        guard let relay = GroupsFeedStore.shared.page.relay?.url, !RelayBlocklist.isBlocked(relay) else { return nil }
        return [relay]
    }

    /// The New Posts pill folds with the iPhone's bars.
    var foldsNewPostsPill: Bool {
        #if os(iOS)
        isCompactWidth
        #else
        false
        #endif
    }

    @ViewBuilder
    private func groupsFeedRow(_ note: FeedNote) -> some View {
        let row = feedNoteRowContent(
            note: note,
            profile: nostrService.profiles[note.pubkey],
            rowData: FeedNoteRowData.resolve(for: note, feedService: feedService, nostrService: nostrService),
            parentIsNext: false
        )
        .onAppear { nostrService.fetchMissingProfiles(for: [note.pubkey]) }
        #if os(iOS)
        row
            .contentShape(Rectangle())
            .cleanTap { openNoteDetail(note) }
            .environment(\.openNote, openNoteAction)
        #else
        row.cleanTap { openGroupsFeedNote(note) }
        #endif
    }

    private func groupsFeedGrid(_ notes: [FeedNote]) -> some View {
        let columns = AdaptiveLayout.columns(width: mediaGridWidth, ideal: 180, spacing: 2, minimum: 3, maximum: 7)
        return LazyVGrid(columns: columns, spacing: 2) {
            ForEach(notes) { note in
                if let url = note.mediaURLs.first {
                    gridCell(for: note, url: url)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            galleryDragOffset = .zero
                            selectedGridMediaNoteId = note.id
                            hold(notes)
                            gridMediaViewer = GridMediaViewerRoute(notes: notes)
                        }
                        .onLongPressGesture(minimumDuration: 0.5) { openGroupsFeedNote(note) }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Post with \(FeedMediaType.fromExtension(url) == .video ? "a video" : "a picture")")
                        .accessibilityAddTraits(.isButton)
                        .onAppear { GroupsFeedModel.shared.rowAppeared(note.id, in: notes) }
                }
            }
        }
        .measureWidth { mediaGridWidth = $0 }
        .padding(.horizontal, 2)
    }

    /// Opened by its id: the note screen finds it here rather than asking other relays for it.
    private func openGroupsFeedNote(_ note: FeedNote) {
        hold([note])
        showingNoteId = note.id
    }

    private func hold(_ notes: [FeedNote]) {
        var cache = feedService.parentNotesCache
        for note in notes where cache[note.id] == nil { cache[note.id] = note }
        feedService.parentNotesCache = cache
    }
}
