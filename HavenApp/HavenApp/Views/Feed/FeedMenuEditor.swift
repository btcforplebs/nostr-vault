import SwiftUI

// MARK: - Feed picker editor

/// Star and reorder the feeds in the feed picker. Starred feeds (at most
/// six) are listed in the picker; the rest are under its "More feeds" row.
/// Following is the home feed, so it is always starred.
struct FeedMenuEditor: View {
    let onDismiss: () -> Void
    @AppStorage(FeedMode.menuOrderKey) private var orderRaw = ""
    @AppStorage(FeedMode.menuHiddenKey) private var hiddenRaw = ""
    @AppStorage(FeedMode.menuStarredKey) private var starredRaw: String?
    @State private var order: [FeedMode] = []
    @State private var starred: Set<FeedMode> = []
    private var isFull: Bool { starred.count >= FeedMenuOrder.starredCap }
    private var isDefault: Bool { order == FeedMode.allCases && starred == Set(FeedMode.defaultStarred) }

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
                        order = FeedMode.allCases
                        starred = Set(FeedMode.defaultStarred)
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
            order = FeedMode.menuOrder(orderRaw)
            starred = Set(FeedMode.menuModes(order: orderRaw, hidden: hiddenRaw, starred: starredRaw))
        }
    }

    private func row(_ mode: FeedMode) -> some View {
        let isPinned = mode == .following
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
            : isLocked ? Text("Six feeds are starred. Unstar one first.")
            : Text("Lists this feed in the feed picker, or moves it to More feeds"))
    }

    private func save() {
        orderRaw = order == FeedMode.allCases ? "" : FeedMenuOrder.encode(order.map(\.rawValue))
        // Reset clears the setting, so a later change to the defaults
        // reaches this reader too. The old show/hide list is retired once a
        // starred list is saved.
        starredRaw = isDefault ? nil : FeedMenuOrder.encode(order.filter { starred.contains($0) || $0 == .following }.map(\.rawValue))
        hiddenRaw = ""
        // An unstarred feed stays open: it is still under More feeds.
    }
}
