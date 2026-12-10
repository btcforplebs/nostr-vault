import SwiftUI

/// One person's notes in the By person feed, from the Following feed's data,
/// newest first. Notes that arrive while it is open count as seen too.
struct ByPersonNotesView<Row: View, Card: View>: View {
    let pubkey: String
    let notes: [FeedNote]
    /// Threaded view on: Following's conversation cards that hold this
    /// person's notes (`ByPersonThreads`). Nil in the expanded view.
    let threads: [FeedThread<FeedNote>]?
    let profile: FeedProfile?
    let row: (FeedNote) -> Row
    let card: (FeedThread<FeedNote>) -> Card
    let onBack: () -> Void
    let onProfile: () -> Void
    let onNotesChanged: () -> Void

    private var name: String { profile?.bestName ?? ("npub…" + String(pubkey.suffix(6))) }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Button(action: onBack) {
                    Label("People", systemImage: "chevron.left")
                        .font(.appSystem(size: 15, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundColor(Color.accentText)
                .accessibilityIdentifier("byPerson.back")
                Spacer()
                Button(action: onProfile) {
                    HStack(spacing: 8) {
                        Text(name)
                            .font(.appSystem(size: 15, weight: .semibold))
                            .foregroundColor(.ink)
                            .lineLimit(1)
                        AvatarView(url: profile?.pictureURL, pubkey: pubkey, size: 28)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open \(name)'s profile")
            }
            .padding(.horizontal, 16)

            if notes.isEmpty {
                Text("No notes from \(name) in your feed right now.")
                    .font(.appSystem(size: 14))
                    .foregroundColor(.secondary)
                    .padding(.vertical, 40)
            } else if let threads {
                // Same cards and spacing as Following's threaded timeline.
                LazyVStack(spacing: 12) {
                    ForEach(threads) { thread in
                        card(thread).postListRow(inset: 12, gap: 12)
                    }
                }
            } else {
                LazyVStack(spacing: 12) {
                    ForEach(notes) { note in row(note) }
                }
            }
        }
        .onChange(of: notes.first?.id) { _, _ in onNotesChanged() }
    }
}
