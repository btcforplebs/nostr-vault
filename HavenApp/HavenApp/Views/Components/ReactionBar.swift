import SwiftUI

/// The quick reaction bar (plan §5c): your default reaction first (Settings ›
/// Reactions), then 🔥 😂 👏 ❤️ 😮 (🎉 when your default is one of those).
/// The same under a voice room's grid and above a livestream's composer.
/// Web: components/ReactionOverlay.jsx ReactionBar.
struct ReactionBar: View {
    let onPick: (String) -> Void
    @ObservedObject private var config = ConfigService.shared

    var body: some View {
        HStack(spacing: 6) {
            ForEach(ReactionBurst.quickBar(preferred: config.config.defaultReactionEmoji), id: \.self) { emoji in
                Button { onPick(emoji) } label: {
                    Text(emoji)
                        .font(.appSystem(size: 22))
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(Color.platformSecondaryGroupedBackground))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("React \(emoji)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("React")
        .accessibilityIdentifier("reactionBar")
    }
}
