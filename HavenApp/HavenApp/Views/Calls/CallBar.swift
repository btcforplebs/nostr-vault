import SwiftUI

/// The minimised call: a green bar at the top with who and how long. Tap to
/// open the call again, or end it from here.
struct CallBar: View {
    let session: CallSession
    let phase: CallPhase
    let onExpand: () -> Void
    @ObservedObject private var nostr = NostrService.shared

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: session.type == .video ? "video.fill" : "phone.fill")
            Text(nostr.profiles[session.peer]?.shownName ?? String(session.peer.prefix(8)) + "…")
                .lineLimit(1)
            Text("· " + CallText.status(phase, isCaller: session.isCaller))
                .lineLimit(1)
                .opacity(0.85)
            Spacer()
            Button { CallService.shared.hangup() } label: {
                Image(systemName: "phone.down.fill")
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(Color.red))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("End call")
        }
        .font(.appSystem(size: 15, weight: .semibold))
        .foregroundColor(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.green)
        .contentShape(Rectangle())
        .onTapGesture(perform: onExpand)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Opens the call")
    }
}
