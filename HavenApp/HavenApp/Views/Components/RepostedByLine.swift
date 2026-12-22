import SwiftUI

/// "X reposted": who brought a repost into the feed. Tapping the line opens
/// the reposter's profile, as it always has on web (Logen 12-14). Drawn by
/// the feed row, the threaded feed's line, the line opened in place and the note detail.
struct RepostedByLine: View {
    let name: String
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 4) {
                Image(systemName: "arrow.2.squarepath")
                    .font(.appSystem(size: 10, weight: .semibold))
                Text("\(name) reposted")
                    .font(.appSystem(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundColor(.green.opacity(0.7))
            // The whole line is the target, not just the glyphs.
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name) reposted")
        .accessibilityHint("Opens their profile")
    }
}
