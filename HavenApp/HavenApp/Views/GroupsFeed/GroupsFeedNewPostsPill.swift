import SwiftUI

/// "3 New Posts" on the Groups feed while you read further down. Apart from
/// the main feed's pill: these posts wait in `GroupsFeedModel`.
struct GroupsFeedNewPostsPill: View {
    /// Folds with the bars, as the main feed's does (iPhone).
    let folds: Bool
    let jump: () -> Void
    @ObservedObject private var model = GroupsFeedModel.shared

    var body: some View {
        if model.waiting > 0, ConfigService.shared.config.showNewPostsPill {
            NewPostsFold(isEnabled: folds) {
                Button {
                    model.showWaiting()
                    jump()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.up")
                            .font(.appSystem(size: 12, weight: .bold))
                        Text("\(model.waiting) New Posts")
                            .font(.appSystem(size: 13, weight: .bold))
                            .monospacedDigit()
                    }
                    .padding(.vertical, 10)
                    .padding(.horizontal, 20)
                    .background(Capsule().fill(Color.havenPurple)
                        .shadow(color: Color.shade.opacity(0.4), radius: 8, x: 0, y: 4))
                    .foregroundColor(.onAccent)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(model.waiting) new posts, tap to load")
            }
            .padding(.top, 12)
            .ambientPill()
            .transition(.opacity)
            .zIndex(1)
        }
    }
}
