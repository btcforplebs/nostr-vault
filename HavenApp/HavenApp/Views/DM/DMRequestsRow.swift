import SwiftUI

/// The inbox's one plain line while Requests hold something. The tray button
/// alone didn't say so, and a message there looked lost. No count (Logen,
/// 2026-11-04: requests carry no number anywhere).
struct DMRequestsRow: View {
    static let rowId = "requests"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "tray")
                    .accessibilityHidden(true)
                Text("Requests are waiting")
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.appSystem(size: 11, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .font(.appSystem(size: 13))
            .foregroundColor(.secondary)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens messages from people outside your Web of Trust")
    }
}
