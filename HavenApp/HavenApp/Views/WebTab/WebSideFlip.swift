import SwiftUI

#if os(iOS)
/// Flips the WoT tab to its other side: the last button at the top right, in
/// the same spot on both. The Mac's rail has a button for each side instead.
struct WebSideFlip: View {
    /// The side it is on; it goes to the other.
    let from: WebSide
    var width: CGFloat = 36

    var body: some View {
        Button { WebSideStore.shared.show(from.other) } label: {
            WebSideIcon(side: from.other, size: 16, weight: .semibold)
                .foregroundColor(.secondary)
                .frame(width: width, height: IconFilterButton.minHeight)
                // Apple's 44 pt to tap, without moving the layout.
                .padding(.vertical, IconFilterButton.tapSlop)
                .contentShape(Rectangle())
                .padding(.vertical, -IconFilterButton.tapSlop)
        }
        .buttonStyle(.plain)
        .help(from.other.spoken)
        .accessibilityLabel(Text(from.other.spoken))
    }
}

#endif
