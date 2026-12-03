import SwiftUI

/// A section chip under a search bar: an icon, a title and an optional count,
/// purple when on. The Vault's search results and the WoT page's global
/// search share it, so the two panels read alike.
struct SearchChip: View {
    let title: String
    let symbol: String
    var count: Int? = nil
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.appSystem(size: 12, weight: .semibold))
                Text(title)
                    .font(.appSystem(size: 13, weight: .semibold))
                if let count {
                    Text(count.formatted())
                        .font(.appSystem(size: 12, weight: .medium))
                        .foregroundColor(isOn ? .onAccent.opacity(0.8) : .secondary)
                }
            }
            .foregroundColor(isOn ? .onAccent : .primary)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(Capsule().fill(isOn ? Color.havenPurple : Color.secondary.opacity(0.12)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
