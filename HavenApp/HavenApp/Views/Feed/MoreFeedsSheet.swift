import SwiftUI

#if os(iOS)
/// Every feed, opened from the feed picker's last row. The picker lists only
/// the starred feeds (at most `FeedMenuOrder.starredCap`) so it never runs off the top of the
/// screen; this is the way to the rest.
struct MoreFeedsSheet: View {
    let current: FeedMenuEntry
    /// Every feed and By person, in the reader's order.
    let modes: [FeedMenuEntry]
    let starred: Set<FeedMenuEntry>
    let onSelect: (FeedMenuEntry) -> Void
    let onEdit: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(modes, id: \.self) { mode in
                        Button {
                            onSelect(mode)
                            onDismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: mode.symbolName)
                                    .font(.appSystem(size: 16, weight: .semibold))
                                    .foregroundColor(.accentText)
                                    .frame(width: 24)
                                Text(mode.displayName)
                                    .foregroundColor(.primary)
                                Spacer(minLength: 0)
                                if starred.contains(mode) {
                                    Image(systemName: "star.fill")
                                        .font(.appSystem(size: 12))
                                        .foregroundColor(.secondary)
                                        .accessibilityHidden(true)
                                }
                                if mode == current {
                                    Image(systemName: "checkmark")
                                        .font(.appSystem(size: 15, weight: .semibold))
                                        .foregroundColor(.accentText)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(mode.displayName))
                        .accessibilityValue(Text(starred.contains(mode) ? "Starred" : ""))
                        .accessibilityAddTraits(mode == current ? .isSelected : [])
                    }
                } footer: {
                    Text("Starred feeds are listed in the feed picker. Change them in Edit Feeds.")
                }
            }
            .navigationTitle("More feeds")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Edit Feeds") {
                        onDismiss()
                        onEdit()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onDismiss)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
#endif
