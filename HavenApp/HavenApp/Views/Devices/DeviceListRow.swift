import SwiftUI

/// One row of Your devices (and the iPad's My devices panel): the kind's
/// icon, the name, "● Connected" / "○ Last seen …" / "Copying… 40%", and the
/// kind with the one fact that matters for it. Android: DeviceRow in
/// `ui/screens/devices/DevicesScreen.kt`.
struct DeviceListRow: View {
    let kind: DevicesPageLogic.Kind
    let name: String
    let status: DevicesPageLogic.Status
    let detail: String
    /// Listed in the owner's media servers by its web address.
    var isPublicOnWeb = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: kind.icon)
                .font(.appSystem(size: 18))
                .foregroundColor(.accentText)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(name).font(.appBody).lineLimit(1)
                    if isPublicOnWeb {
                        Text("Public on the web")
                            .font(.appCaption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.havenPurple.opacity(0.15)))
                            .foregroundColor(.accentText)
                    }
                }
                Text(detail)
                    .font(.appCaption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            DeviceStatusLabel(status: status)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

/// "● Connected" or "○ Last seen 2 h ago".
struct DeviceStatusLabel: View {
    let status: DevicesPageLogic.Status

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(status.on ? Color.havenOnline : Color.clear)
                .overlay(Circle().stroke(status.on ? Color.havenOnline : Color.secondary, lineWidth: 1.2))
                .frame(width: 8, height: 8)
            Text(status.text)
                .font(.appCaption)
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
    }
}
