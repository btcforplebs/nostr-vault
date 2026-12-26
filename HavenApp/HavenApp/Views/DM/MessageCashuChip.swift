import SwiftUI

/// A Cashu token in a message: what it is, and Copy. It isn't read, checked or
/// redeemed here, and its mint is never contacted.
struct MessageCashuChip: View {
    let token: String
    @State private var copied = false

    var body: some View {
        HStack(spacing: 10) {
            Text("Cashu token")
                .font(.appSystem(size: 14, weight: .semibold))
                .foregroundColor(.primary)
                .lineLimit(1)
            Button {
                PlatformClipboard.copy(token)
                copied = true
                Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
            } label: {
                // "Copied" is the wider word: it holds the place, so the chip never changes size.
                Text("Copied").hidden()
                    .overlay { Text(copied ? "Copied" : "Copy") }
                    .font(.appSystem(size: 13, weight: .medium))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 36)
                    .background(Color.primary.opacity(0.08))
                    .clipShape(Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(copied ? "Token copied" : "Copy token")
        }
        .padding(.leading, 12)
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.platformTertiaryGroupedBackground))
        .accessibilityElement(children: .contain)
    }
}
