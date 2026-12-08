import SwiftUI

/// The folded tab bar's stand-in for the "in a room" capsule
/// (GroupVoiceInRoomBar): a small green disc with the microphone on it, left
/// of the now-playing disc. Tap mutes and unmutes, so the room keeps going in
/// the background while you scroll; hold for Open room and Leave. A
/// listen-only pass (or a join still connecting) opens the room instead.
/// Nothing at all when not in a room, so the folded bar is unchanged.
struct CollapsedVoiceRoomButton: View {
    @ObservedObject private var voice = GroupVoiceService.shared
    @EnvironmentObject var nostrService: NostrService
    @State private var showingRoom = false

    private static let size: CGFloat = 36

    var body: some View {
        let session = voice.session
        if let ref = session.ref, let tap = session.collapsedTap {
            Button {
                switch tap {
                case .toggleMute: voice.toggleMute()
                case .openRoom: showingRoom = true
                }
            } label: {
                ZStack {
                    Circle().fill(session.muted && tap == .toggleMute ? Color.red : Color.green)
                    if session.phase == .joining {
                        ProgressView().controlSize(.mini).tint(.white)
                    } else {
                        Image(systemName: session.micSymbol)
                            .font(.appSystem(size: 14, weight: .bold))
                            .foregroundColor(.white)
                            .symbolEffect(.variableColor.iterative, isActive: !session.speaking.isEmpty)
                    }
                }
                .frame(width: Self.size, height: Self.size)
                .overlay {
                    // Someone is talking: a ring, like the room's avatars.
                    Circle()
                        .stroke(Color.green.opacity(session.speaking.isEmpty ? 0.35 : 0.9), lineWidth: 2)
                        .padding(-3)
                }
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("collapsedVoiceRoom")
            .accessibilityLabel(session.collapsedLabel)
            .accessibilityValue(GroupService.shared.displayName(ref))
            .accessibilityAction(named: "Open the voice room") { showingRoom = true }
            .accessibilityAction(named: "Leave the voice room") { Task { await voice.leave() } }
            .contextMenu {
                Button { showingRoom = true } label: { Label("Open room", systemImage: "waveform") }
                Button(role: .destructive) { Task { await voice.leave() } } label: {
                    Label("Leave", systemImage: "phone.down.fill")
                }
            }
            .sheet(isPresented: $showingRoom) {
                NavigationStack { GroupVoiceRoomView(ref: ref) }
                    .environmentObject(nostrService)
            }
        }
    }
}
