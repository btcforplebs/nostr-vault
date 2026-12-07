import SwiftUI

/// Said where a Zap button would be when the artist's profile has no
/// lightning address (lud16/lud06), so a missing button isn't a mystery.
struct AudioNoZapsNote: View {
    let artist: String
    var compact = false
    var inset: CGFloat = 14

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "bolt.slash")
            Text(compact ? "No zaps" : "Can't take zaps").lineLimit(1)
        }
        .font(.appSystem(size: compact ? 11 : 13, weight: .medium))
        .foregroundColor(.secondary)
        .padding(.horizontal, compact ? 0 : inset)
        .padding(.vertical, compact ? 4 : 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(artist) can't take zaps: no lightning address on their profile")
    }
}
