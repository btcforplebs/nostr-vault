import SwiftUI

// MARK: - Feed picker editor

/// Star and reorder the feeds in the feed picker. Starred feeds (at most
/// `FeedMenuOrder.starredCap`) are listed in the picker; the rest are under
/// its "More feeds" row. By person is starred and ordered like a feed.
/// Following is the home feed, so it is always starred.
struct FeedMenuEditor: View {
    let onDismiss: () -> Void
    @AppStorage(FeedMode.menuOrderKey) private var orderRaw = ""
    @AppStorage(FeedMode.menuHiddenKey) private var hiddenRaw = ""
    @AppStorage(FeedMenuEntry.starredKey) private var starredRaw: String?
    @AppStorage(FeedMode.menuStarredKey) private var legacyStarredRaw: String?
    @State private var order: [FeedMenuEntry] = []
    @State private var starred: Set<FeedMenuEntry> = []
    private var isFull: Bool { starred.count >= FeedMenuOrder.starredCap }
    private var isDefault: Bool { order == FeedMenuEntry.allCases && starred == Set(FeedMenuEntry.defaultStarred) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(order, id: \.self) { mode in
                        row(mode)
                    }
                    .onMove { from, to in
                        order.move(fromOffsets: from, toOffset: to)
                        save()
                    }
                } footer: {
                    Text("Star up to \(FeedMenuOrder.starredCap) feeds to list them in the feed picker; the rest are under More feeds. Drag to change the order. Following is always starred.")
                }
                Section {
                    Button("Reset to Default") {
                        order = FeedMenuEntry.allCases
                        starred = Set(FeedMenuEntry.defaultStarred)
                        save()
                    }
                    .disabled(isDefault)
                }
            }
            #if os(iOS)
            // Always reorderable: the drag handles are the point of this screen.
            .environment(\.editMode, .constant(.active))
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .navigationTitle("Edit Feeds")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onDismiss)
                }
            }
        }
        .onAppear {
            order = FeedMenuEntry.menuOrder(orderRaw)
            starred = Set(FeedMenuEntry.starred(order: orderRaw, hidden: hiddenRaw, starred: starredRaw,
                                                legacyStarred: legacyStarredRaw))
        }
    }

    private func row(_ mode: FeedMenuEntry) -> some View {
        let isPinned = mode == FeedMenuEntry.pinned
        let isShown = isPinned || starred.contains(mode)
        // Full: an unstarred feed can't be starred until one is unstarred.
        let isLocked = isPinned || (!isShown && isFull)
        return Button {
            guard !isLocked else { return }
            if isShown { starred.remove(mode) } else { starred.insert(mode) }
            save()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isShown ? "star.fill" : "star")
                    .font(.appSystem(size: 20))
                    .foregroundColor(isShown ? (isPinned ? .secondary : .accentText) : .secondary)
                Image(systemName: mode.symbolName)
                    .font(.appSystem(size: 16, weight: .semibold))
                    .foregroundColor(isShown ? .accentText : .secondary)
                    .frame(width: 24)
                Text(mode.displayName)
                    .foregroundColor(isShown ? .primary : .secondary)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(mode.displayName))
        .accessibilityValue(Text(isShown ? "Starred" : "Not starred"))
        .accessibilityHint(isPinned ? Text("Always starred")
            : isLocked ? Text("\(FeedMenuOrder.starredCap) feeds are starred. Unstar one first.")
            : Text("Lists this feed in the feed picker, or moves it to More feeds"))
    }

    private func save() {
        orderRaw = order == FeedMenuEntry.allCases ? "" : FeedMenuOrder.encode(order.map(\.rawValue))
        // Reset clears the setting, so a later change to the defaults
        // reaches this reader too. The old show/hide list is retired once a
        // starred list is saved.
        starredRaw = isDefault ? nil : FeedMenuOrder.encode(order.filter { starred.contains($0) || $0 == FeedMenuEntry.pinned }.map(\.rawValue))
        // The pre-By-person starred list is carried over once (into
        // `starred` on appear) and retired here, so Reset really resets.
        legacyStarredRaw = nil
        hiddenRaw = ""
        // An unstarred feed stays open: it is still under More feeds.
    }
}
