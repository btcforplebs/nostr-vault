import SwiftUI

/// Title and "author · loops · year" for an archived Vine on a Reels page.
/// The author is the Vine user name from the archive, not the Nostr account
/// that re-published it.
struct ClassicVineDetails: View {
    let vine: ClassicVine

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(vine.title ?? "Classic vine")
                .font(.appSystem(size: 15, weight: .semibold))
                .lineLimit(2)
            HStack(spacing: 5) {
                Image(systemName: "arrow.2.squarepath")
                    .font(.appSystem(size: 11, weight: .bold))
                Text(vine.byline)
                    .font(.appSystem(size: 13, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundColor(.white.opacity(0.85))
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("reels.classic.details")
    }
}
