import SwiftUI

/// The DM send button's face: the plain arrow for words or one item, a
/// "Send 5" pill for several, and "Retry 2" when only failed ones are left
/// (DMMultiAttach.label).
struct DMSendButtonLabel: View {
    let label: DMMultiAttach.SendLabel
    let enabled: Bool

    var body: some View {
        switch label {
        case .arrow:
            Image(systemName: "arrow.up")
                .font(.appSystem(size: 15, weight: .bold))
                .foregroundColor(.onAccent)
                .frame(width: 34, height: 34)
                .background(enabled ? Color.havenPurple : Color.secondary.opacity(0.25))
                .clipShape(Circle())
        case .send(let count):
            pill("Send \(count)", systemImage: "arrow.up")
        case .retry(let count):
            pill("Retry \(count)", systemImage: "arrow.clockwise")
        }
    }

    private func pill(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(.appSystem(size: 14, weight: .semibold))
            .foregroundColor(.onAccent)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(enabled ? Color.havenPurple : Color.secondary.opacity(0.25))
            .clipShape(Capsule())
    }
}
