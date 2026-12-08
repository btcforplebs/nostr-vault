import SwiftUI

/// Stands in for a reply's parent preview when the mute list hides the parent
/// (a muted word, hashtag or thread). The reply still reads; the muted text
/// isn't drawn. A tap opens the post, for a reader who wants it anyway.
struct MutedParentLine: View {
    let parent: FeedNote

    var body: some View {
        NoteNavigationLink(note: parent) {
            HStack(spacing: 8) {
                Image(systemName: "eye.slash")
                    .font(.appSystem(size: 12, weight: .regular))
                    .foregroundColor(.secondary)
                Text("Post hidden by your mute list")
                    .font(.appSystem(size: 13, weight: .regular))
                    .foregroundColor(.secondary)
                Spacer(minLength: 0)
                Text("Show")
                    .font(.appSystem(size: 13, weight: .semibold))
                    .foregroundColor(.accentText)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the hidden post")
    }
}
