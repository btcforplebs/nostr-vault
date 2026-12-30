import SwiftUI

/// Flips the WoT tab to its other side: the last button at the top right, in
/// the same spot on both.
struct WebSideFlip: View {
    /// The side it is on; it goes to the other.
    let from: WebSide
    var width: CGFloat = 36

    var body: some View {
        Button { WebSideStore.shared.show(from.other) } label: {
            #if os(iOS)
            WebSideIcon(side: from.other, size: 16, weight: .semibold)
                .foregroundColor(.secondary)
                .frame(width: width, height: IconFilterButton.minHeight)
                // Apple's 44 pt to tap, without moving the layout.
                .padding(.vertical, IconFilterButton.tapSlop)
                .contentShape(Rectangle())
                .padding(.vertical, -IconFilterButton.tapSlop)
            #else
            WebSideIcon(side: from.other, size: 14)
            #endif
        }
        #if os(iOS)
        .buttonStyle(.plain)
        #endif
        .help(from.other.spoken)
        .accessibilityLabel(Text(from.other.spoken))
    }
}
