import SwiftUI

/// The small capital tag under a relay's name.
struct RelayTag: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text)
            .font(.appSystem(size: 9, weight: .bold))
            .foregroundColor(tint)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 3).fill(tint.opacity(0.15)))
            .fixedSize()
    }
}
