import SwiftUI

/// How many messages are new, on a chat's row or a relay's picture: grey for
/// a quiet chat. Nothing at 0.
struct UnreadCount: View {
    let count: Int
    var quiet = false

    var body: some View {
        if count > 0 {
            Text(MessagesRelay.badge(count))
                .font(.appSystem(size: 12.5, weight: .bold))
                .monospacedDigit()
                .foregroundColor(quiet ? .secondary : .onAccent)
                .padding(.horizontal, 7)
                .frame(minWidth: 22, minHeight: 22)
                .background(Capsule().fill(quiet ? Color.platformTertiaryGroupedBackground : Color.havenPurple))
                .fixedSize()
                .accessibilityLabel(Text("\(count) unread"))
        }
    }
}
