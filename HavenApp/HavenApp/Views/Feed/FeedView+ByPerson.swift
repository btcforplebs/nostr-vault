import SwiftUI

extension FeedView {
    /// By person: the Following feed grouped by author (ByPersonView). Rows
    /// inside a person open and act like the main timeline's.
    func byPersonFeedView(_ proxy: ScrollViewProxy) -> some View {
        // Threaded view on: a person's notes come in Following's own
        // conversation cards (same grouping, same card), not loose rows.
        ByPersonView(onScreen: byPersonOnScreen,
                     threads: isThreadedModeActive ? feedThreads : nil,
                     onProfile: { showingProfileKey = IdentifiableString(id: $0) },
                     scrollTo: { scrollByPerson(proxy, to: $0) }) { note in
            let row = feedNoteRowContent(
                note: note,
                profile: nostrService.profiles[note.pubkey],
                rowData: rowDataCache[note.id] ?? FeedNoteRowData.resolve(for: note, feedService: feedService, nostrService: nostrService),
                parentIsNext: false
            )
            #if os(iOS)
            row
                .contentShape(Rectangle())
                .cleanTap { openNoteDetail(note) }
                .environment(\.openNote, openNoteAction)
            #else
            row.cleanTap { showingNoteId = note.id }
            #endif
        } card: { thread in
            feedThreadCard(thread, proxy: proxy)
        }
        // The feed list hands its rows their actions only in its own
        // timeline branch, so By person gives its rows and cards the same
        // FeedActions itself; without it every button (like, repost, zap,
        // menu) ran the empty default and did nothing.
        .environment(\.feedActions, feedActionsValue)
        .onReceive(ByPersonStore.shared.$openPubkey) { byPersonOpen = $0 }
    }

    /// The person view is uncovered: no note pushed on top (iOS) or open
    /// beside it (Mac).
    var byPersonOnScreen: Bool {
        #if os(iOS)
        nav.isAtRoot
        #else
        showingNoteId == nil
        #endif
    }

    /// Opening a person or picking By person starts at the top; Back
    /// returns to the tapped row, where it was on screen. Next runloop turn, once the swapped-in
    /// rows exist.
    func scrollByPerson(_ proxy: ScrollViewProxy, to target: ByPersonScroll) {
        DispatchQueue.main.async {
            switch target {
            case .top: proxy.scrollTo("top", anchor: .top)
            case .row(let pubkey, let y): proxy.scrollTo(ByPersonScroll.anchorId(for: pubkey), anchor: UnitPoint(x: 0.5, y: y))
            }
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

extension FeedView {
    /// The feed or By person the picker shows as current.
    var currentMenuEntry: FeedMenuEntry {
        showsByPerson ? .byPerson : .feed(feedService.feedMode)
    }

    /// A picker row picked: a feed, or By person.
    func selectMenuEntry(_ entry: FeedMenuEntry) {
        switch entry {
        case .byPerson: selectByPerson()
        case .feed(let mode): selectFeed(mode)
        }
    }

    #if os(macOS)
    /// One row of the Mac header's feed menu, checked when current.
    func macFeedMenuButton(_ entry: FeedMenuEntry) -> some View {
        Button(action: { selectMenuEntry(entry) }) {
            if currentMenuEntry == entry {
                Label(entry.displayName, systemImage: "checkmark")
            } else {
                Text(entry.displayName)
            }
        }
    }
    #endif
}
