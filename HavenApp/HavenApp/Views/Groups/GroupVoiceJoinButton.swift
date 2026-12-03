import SwiftUI

/// The voice room button at the top right of a group chat, beside ⓘ
/// (Logen 629af962; it replaced the Join bar): Join when the group has a
/// room and you're not in it, a spinner while joining, Open once you're in.
/// Hidden when the group's 39000 has no room. Joining opens the room sheet.
/// Android twin: ui/screens/groups/GroupVoiceBar.kt (still a bar there).
struct GroupVoiceJoinButton: View {
    let ref: GroupRef
    @Binding var showingRoom: Bool
    @ObservedObject private var groups = GroupService.shared
    @ObservedObject private var voice = GroupVoiceService.shared

    var body: some View {
        if groups.voiceSupport(ref)?.hasRoom == true {
            if voice.session.isIn(ref) {
                if voice.session.phase == .joining {
                    ProgressView().controlSize(.small)
                } else {
                    Button { showingRoom = true } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "headphones")
                            Text("Open")
                        }
                        .font(.appSystem(size: 14, weight: .semibold))
                        .foregroundColor(.accentText)
                    }
                    .help("Open the voice room")
                    .accessibilityHint("Opens the voice room")
                }
            } else {
                Button {
                    showingRoom = true
                    Task { await voice.join(ref) }
                } label: {
                    // Icon and word both: a toolbar shows a bare Label as its icon only.
                    HStack(spacing: 4) {
                        Image(systemName: "headphones")
                        Text("Join")
                    }
                    .font(.appSystem(size: 14, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.havenPurple)
                .controlSize(.small)
                .disabled(!groups.canSign)
                .help("Join the voice room")
                .accessibilityHint("Joins the group's voice room")
            }
        }
    }
}
