import SwiftUI

/// Voice and video call buttons for a chat's toolbar. Hidden while calls are
/// off, disabled during another call or with someone you blocked.
struct DMCallButtons: View {
    let peer: String
    let isBlocked: Bool
    @ObservedObject private var calls = CallService.shared

    var body: some View {
        if CallService.isAvailable {
            HStack(spacing: 4) {
                button(.voice, image: "phone", label: "Voice call")
                button(.video, image: "video", label: "Video call")
            }
        }
    }

    private func button(_ type: CallMediaType, image: String, label: String) -> some View {
        Button { calls.call(peer, type: type) } label: {
            Image(systemName: image)
        }
        .disabled(isBlocked || calls.phase.isActive)
        .help(label)
        .accessibilityLabel(label)
    }
}
