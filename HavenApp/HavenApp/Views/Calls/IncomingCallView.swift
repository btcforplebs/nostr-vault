import SwiftUI

/// Someone you follow is calling: who, what kind of call, the privacy line,
/// Decline and Accept. Nothing about your network leaves before Accept.
struct IncomingCallView: View {
    let session: CallSession
    @ObservedObject private var nostr = NostrService.shared

    var body: some View {
        let profile = nostr.profiles[session.peer]
        VStack(spacing: 20) {
            Spacer()
            AvatarView(url: profile?.pictureURL, pubkey: session.peer, size: 112)
            VStack(spacing: 6) {
                Text(profile?.shownName ?? String(session.peer.prefix(8)) + "…")
                    .font(.appSystem(size: 26, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text(CallText.kind(session.type))
                    .font(.appSystem(size: 16))
                    .foregroundColor(.white.opacity(0.75))
            }
            Spacer()
            Text(CallText.privacy)
                .font(.appSystem(size: 13))
                .foregroundColor(.white.opacity(0.7))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            HStack(spacing: 64) {
                CallRoundButton(systemImage: "phone.down.fill", label: "Decline", tint: .red) {
                    CallService.shared.decline()
                }
                CallRoundButton(systemImage: session.type == .video ? "video.fill" : "phone.fill",
                                label: "Accept", tint: .green) {
                    CallService.shared.accept()
                }
            }
            .padding(.bottom, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CallBackground())
    }
}

/// The big round call buttons, with their label under them.
struct CallRoundButton: View {
    let systemImage: String
    let label: String
    var tint: Color = Color.white.opacity(0.18)
    var isOn = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundColor(isOn ? .black : .white)
                    .frame(width: 68, height: 68)
                    .background(Circle().fill(isOn ? Color.white : tint))
                Text(label)
                    .font(.appSystem(size: 13))
                    .foregroundColor(.white)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Dark backdrop for the call screens, the same in light and dark mode.
struct CallBackground: View {
    var body: some View {
        LinearGradient(colors: [Color(white: 0.16), Color(white: 0.05)], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
    }
}
