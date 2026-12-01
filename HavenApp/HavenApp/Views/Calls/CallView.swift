import SwiftUI

/// The call you placed or accepted: who, its state (or how long it has run,
/// or why it ended), their video full screen with yours in a corner, and
/// mute, camera, minimise and hang up.
struct CallView: View {
    let session: CallSession
    let phase: CallPhase
    var onMinimize: (() -> Void)?
    @ObservedObject private var media = CallMedia.shared
    @ObservedObject private var nostr = NostrService.shared
    @State private var connectedAt: Date?

    var body: some View {
        let profile = nostr.profiles[session.peer]
        ZStack {
            CallBackground()
            if let remote = media.remoteVideo, phase == .connected {
                CallVideoView(track: remote).ignoresSafeArea()
            }
            VStack(spacing: 14) {
                HStack {
                    if let onMinimize, phase.isActive {
                        Button(action: onMinimize) {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundColor(.white)
                                .frame(width: 44, height: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Minimize call")
                    }
                    Spacer()
                }
                if media.remoteVideo == nil || phase != .connected {
                    AvatarView(url: profile?.pictureURL, pubkey: session.peer, size: 104)
                        .padding(.top, 24)
                }
                Text(profile?.shownName ?? String(session.peer.prefix(8)) + "…")
                    .font(.appSystem(size: 24, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .shadow(radius: 4)
                statusLine
                if phase == .offering {
                    Text(CallText.privacy)
                        .font(.appSystem(size: 13))
                        .foregroundColor(.white.opacity(0.7))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
                Spacer()
                controls.padding(.bottom, 36)
            }
            .padding(.horizontal, 12)
            if let local = media.localVideo, media.isCameraOn, phase.isActive {
                VStack {
                    HStack {
                        Spacer()
                        CallVideoView(track: local)
                            .frame(width: 110, height: 150)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .padding(16)
                    }
                    Spacer()
                }
            }
        }
        .onChange(of: phase) { _, new in
            if new == .connected, connectedAt == nil { connectedAt = Date() }
        }
        .onAppear { if phase == .connected { connectedAt = Date() } }
    }

    @ViewBuilder private var statusLine: some View {
        Group {
            if phase == .connected, let connectedAt {
                TimelineView(.periodic(from: connectedAt, by: 1)) { context in
                    Text(CallText.duration(Int(context.date.timeIntervalSince(connectedAt))))
                        .monospacedDigit()
                }
            } else {
                Text(CallText.status(phase, isCaller: session.isCaller))
            }
        }
        .font(.appSystem(size: 16))
        .foregroundColor(.white.opacity(0.85))
        .multilineTextAlignment(.center)
        .padding(.horizontal, 24)
        .shadow(radius: 4)
    }

    @ViewBuilder private var controls: some View {
        if phase.isActive {
            HStack(spacing: 28) {
                CallRoundButton(systemImage: media.isMuted ? "mic.slash.fill" : "mic.fill",
                                label: media.isMuted ? "Unmute" : "Mute", isOn: media.isMuted) {
                    media.setMuted(!media.isMuted)
                }
                if session.type == .video {
                    CallRoundButton(systemImage: media.isCameraOn ? "video.fill" : "video.slash.fill",
                                    label: media.isCameraOn ? "Camera off" : "Camera on", isOn: !media.isCameraOn) {
                        media.setCameraOn(!media.isCameraOn)
                    }
                }
                CallRoundButton(systemImage: "phone.down.fill", label: "End", tint: .red) {
                    CallService.shared.hangup()
                }
            }
        }
    }
}
