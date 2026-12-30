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
                GroupsFeedNewPostsButton(count: model.waiting, compact: false, jump: jump)
            }
            .padding(.top, 12)
            .ambientPill()
            .transition(.opacity)
            .zIndex(1)
        }
    }
}

#if os(iOS)
/// Its small twin between the folded bar's circles, as on the main feed (`foldedNewPostsPill`).
struct GroupsFeedFoldedNewPostsPill: View {
    @ObservedObject private var model = GroupsFeedModel.shared

    var body: some View {
        if model.waiting > 0, ConfigService.shared.config.showNewPostsPill {
            ChromeFold(inverted: true) {
                GroupsFeedNewPostsButton(count: model.waiting, compact: true) {
                    NotificationCenter.default.post(name: NSNotification.Name("ScrollToTop"), object: nil)
                }
            }
            .frame(height: 0)
            .offset(y: 22)
            .ambientPill()
            .transition(.opacity)
        }
    }
}
#endif

private struct GroupsFeedNewPostsButton: View {
    let count: Int
    let compact: Bool
    let jump: () -> Void

    var body: some View {
        Button {
            jump()
            GroupsFeedModel.shared.showWaitingAtTop()
        } label: {
            HStack(spacing: compact ? 4 : 8) {
                Image(systemName: "arrow.up")
                    .font(.appSystem(size: compact ? 11 : 12, weight: .bold))
                Text(compact ? (count > 99 ? "99+" : "\(count)") : "\(count) New Posts")
                    .font(.appSystem(size: compact ? 12 : 13, weight: .bold))
                    .monospacedDigit()
            }
            .padding(.vertical, compact ? 5 : 10)
            .padding(.horizontal, compact ? 10 : 20)
            .background(Capsule().fill(Color.havenPurple)
                .shadow(color: Color.shade.opacity(0.4), radius: compact ? 4 : 8, x: 0, y: compact ? 2 : 4))
            .foregroundColor(.onAccent)
            // The small pill's tap target, without growing the pill.
            .padding(compact ? 8 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(count) new posts, tap to load")
    }
}
