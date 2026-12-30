import SwiftUI

/// "No Messages Yet", under the groups on Messages.
struct DMInboxEmptyView: View {
    var body: some View {
        VStack(spacing: 20) {
            ZStack {
                Circle()
                    .fill(Color.havenPurple.opacity(0.08))
                    .frame(width: 100, height: 100)
                Circle()
                    .fill(Color.havenPurple.opacity(0.05))
                    .frame(width: 130, height: 130)
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.appSystem(size: 36, weight: .light))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [.accentText, .havenPurpleLight],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            }
            VStack(spacing: 8) {
                Text(String(localized: "dm.inbox.empty.title"))
                    .font(.appSystem(size: 18, weight: .semibold))
                    .foregroundColor(.primary)
                Text(String(localized: "dm.inbox.empty.subtitle"))
                    .font(.appSystem(size: 14))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(2)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.vertical, 36)
    }
}
