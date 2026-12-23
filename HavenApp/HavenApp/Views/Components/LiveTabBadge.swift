import SwiftUI

/// The small "LIVE" tag on the Messages tab (dock, iPad rail, Mac rail)
/// while a joined group's voice room has someone in it (`GroupLiveBadge`).
/// Sits on the icon's top-left so it never covers the red unread dot.
struct LiveTabBadge: View {
    let isShown: Bool

    var body: some View {
        if isShown {
            Text("LIVE")
                .font(.system(size: 7, weight: .heavy))
                .tracking(0.3)
                .foregroundStyle(.white)
                .padding(.horizontal, 3)
                .padding(.vertical, 1.5)
                .background(Capsule().fill(Color.liveGreen))
                .fixedSize()
                .accessibilityLabel(Text("Voice room live"))
                .transition(ShellMotion.grow(from: 0, anchor: .center))
        }
    }
}

extension Color {
    /// Live voice rooms: a green dark enough for white text at small sizes
    /// (#17803A, about 5:1), where system green is about 2:1.
    static let liveGreen = Color(red: 0x17 / 255, green: 0x80 / 255, blue: 0x3A / 255)
}
