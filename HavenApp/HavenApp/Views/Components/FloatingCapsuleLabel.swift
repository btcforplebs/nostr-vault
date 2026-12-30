import SwiftUI

/// The face of a named floating button (My Web, My Relays): an icon and a
/// word on the accent capsule, as tall as the mini player beside it.
struct FloatingCapsuleLabel<Icon: View>: View {
    let title: String
    @ViewBuilder let icon: Icon

    var body: some View {
        HStack(spacing: 6) {
            icon
            Text(title)
                .font(.appSystem(size: 14, weight: .bold, design: .rounded))
        }
        .foregroundColor(.onAccent)
        .frame(height: FloatingButtonRow.buttonHeight)
        .padding(.horizontal, 18)
        .background(
            Capsule()
                .fill(LinearGradient(colors: [Color.havenPurple, Color.havenPurpleLight],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .shadow(color: Color.havenPurple.opacity(0.35), radius: 8, x: 0, y: 4)
        )
    }
}
