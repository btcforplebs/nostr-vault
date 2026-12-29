import SwiftUI

// MARK: - Feed Tab Hold Picker

/// The Feed tab: tap for the feed, press and hold, slide onto a feed and let
/// go to switch to it (`DockHoldMenu`). Closest to the finger first: the menu
/// grows upward from the tab, so the first feed in the reader's order (Edit
/// Feeds) sits right above it. Hidden feeds are left out.
struct FeedTabHoldItem: View {
    let selected: Bool
    /// Not observed: read when a hold lands or a feed is picked. Watching it
    /// rebuilt the tab on every live note (dock perf review 2026-11-29 #1).
    let feedService: FeedService
    @ObservedObject private var feedMode = DockFeedMode.shared
    let onTap: () -> Void
    /// On the Duo's side rail: the menu opens beside the tab.
    var beside = false

    var body: some View {
        DockHoldButton(onTap: onTap, entries: entries, onPick: pick, beside: beside, editsDock: !beside) {
            VStack(spacing: 4) {
                Image(systemName: "person.2.wave.2")
                    .font(.appSystem(size: 20, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.accentText : Color.ink)
                    .frame(height: 24)
                Text("Feed")
                    .font(.appSystem(size: 10, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.accentText : Color.ink)
            }
            .frame(maxWidth: .infinity)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Feed")
        .accessibilityValue(feedMode.mode.displayName)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint("Hold to pick a feed")
        .accessibilityAction { onTap() }
        .editDockAction(!beside)
        .accessibilityActions {
            ForEach(FeedMenuEntry.starredFromSettings, id: \.self) { entry in
                Button(entry.displayName) { pick(entry.rawValue) }
            }
        }
    }

    /// The starred feeds and By person (when starred), in the reader's
    /// order, as in the feed picker.
    private func entries() -> [DockHoldEntry] {
        let byPerson = ByPersonStore.isOn && feedService.feedMode == .following
        let current: FeedMenuEntry = byPerson ? .byPerson : .feed(feedService.feedMode)
        return FeedMenuEntry.starredFromSettings.map { entry in
            DockHoldEntry(id: entry.rawValue, title: entry.displayName, symbol: entry.symbolName,
                          isCurrent: entry == current)
        }
    }

    private func pick(_ id: String) {
        switch FeedMenuEntry(rawValue: id) {
        case .byPerson: selectByPerson()
        case .feed(let mode): select(mode)
        case nil: return
        }
    }

    private func select(_ mode: FeedMode) {
        // Any pick here, Following included, leaves By person: under By
        // person the mode is already .following, so switchMode alone would
        // do nothing (bug review 2026-12-09 #2, as in #3371).
        ByPersonStore.leave()
        if mode != feedService.feedMode { feedService.switchMode(mode) }
        if !selected { onTap() }
    }

    private func selectByPerson() {
        ByPersonStore.enter()
        if feedService.feedMode != .following { feedService.switchMode(.following) }
        if !selected { onTap() }
    }
}
