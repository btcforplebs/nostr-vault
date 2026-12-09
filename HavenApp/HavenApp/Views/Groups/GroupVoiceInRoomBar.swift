import SwiftUI

/// The "in a room" capsule across the app while you are in a group voice
/// room (group audio G3): which group, the microphone, Leave, and a tap to
/// open the room. It rides in the dock above the tab bar with the music
/// mini player, the same height and glass, so it never covers a screen's
/// header (iPhoneTabView); the Mac docks it at the bottom of the window
/// (MenuBarView). Android twin (G4): ui/screens/groups/GroupVoiceInRoomBar.kt.
struct GroupVoiceInRoomBar: View {
    @ObservedObject private var voice = GroupVoiceService.shared
    @ObservedObject private var groups = GroupService.shared
    @EnvironmentObject var nostrService: NostrService
    @State private var showingRoom = false
    /// "Alice is talking" from the faces (VoiceTalkingFaces), or nil.
    @State private var talkingLine: String?

    var body: some View {
        if let ref = voice.session.ref, voice.session.isActive {
            HStack(spacing: 8) {
                // Who is talking, faces first (Logen 1ec19747); the green
                // waveform when nobody is.
                VoiceTalkingFaces(ref: ref, line: $talkingLine, short: true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(groups.displayName(ref))
                        .font(.appSystem(size: 14, weight: .semibold))
                        .lineLimit(1)
                    Text(talkingLine ?? status)
                        .font(.appSystem(size: 12, weight: talkingLine == nil ? .regular : .medium))
                        .foregroundColor(talkingLine == nil ? .secondary : .green)
                        .lineLimit(1)
                        .accessibilityIdentifier("voiceBarStatus")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Opens the voice room")
                .accessibilityAction { showingRoom = true }
                if voice.session.canToggleMute {
                    Button { voice.toggleMute() } label: {
                        Image(systemName: voice.session.muted ? "mic.slash.fill" : "mic.fill")
                            .font(.appSystem(size: 16, weight: .bold))
                            .foregroundColor(voice.session.muted ? .red : .primary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(voice.session.muted ? "Unmute" : "Mute")
                }
                Button { Task { await voice.leave() } } label: {
                    Image(systemName: "phone.down.fill")
                        .font(.appSystem(size: 14, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Color.red))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Leave the voice room")
            }
            .padding(.leading, 4)
            .padding(.trailing, 2)
            .frame(height: FloatingButtonRow.buttonHeight)
            .foregroundColor(.primary)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.green.opacity(0.55), lineWidth: 1))
            .shadow(color: Color.shade.opacity(0.25), radius: 8, y: 2)
            .contentShape(Capsule())
            .onTapGesture { showingRoom = true }
            .sheet(isPresented: $showingRoom) {
                NavigationStack { GroupVoiceRoomView(ref: ref) }
                    .environmentObject(nostrService)
                    #if os(macOS)
                    .frame(minWidth: 380, minHeight: 460)
                    #endif
            }
        }
    }

    private var status: String {
        let s = voice.session
        if s.phase == .joining { return "Joining voice room…" }
        if s.isListenOnly { return "Listening" }
        let count = s.others.count + 1
        return (s.muted ? "Muted" : "Mic on") + " · \(count) in the room"
    }
}
