import SwiftUI

/// Stands in for a feed row hidden only by a muted word (`MutedWordRows`):
/// one slim line, "Hidden: muted word", and a Show button that reveals this
/// one note until the app restarts (`MutedWordReveal`). When `hidden` is
/// false, or the note has been revealed, the row itself is drawn.
struct MutedWordRow<Content: View>: View {
    let noteId: String
    let hidden: Bool
    @ViewBuilder let content: () -> Content
    @ObservedObject private var reveal = MutedWordReveal.shared

    var body: some View {
        if hidden && !reveal.isRevealed(noteId) {
            HStack(spacing: 8) {
                Image(systemName: "eye.slash")
                    .font(.appSystem(size: 12, weight: .regular))
                    .foregroundColor(.secondary)
                Text("Hidden: muted word")
                    .font(.appSystem(size: 13, weight: .regular))
                    .foregroundColor(.secondary)
                Spacer(minLength: 0)
                Button("Show") { reveal.reveal(noteId) }
                    .font(.appSystem(size: 13, weight: .semibold))
                    .foregroundColor(.accentText)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("mutedWordShow")
                    .accessibilityHint("Shows this post")
            }
            .padding(.vertical, 6)
            // Keeps the Show button's own identifier: set on the stack
            // alone, it replaced every child's.
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("mutedWordRow")
        } else {
            content()
        }
    }
}
