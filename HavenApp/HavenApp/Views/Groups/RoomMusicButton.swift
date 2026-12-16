import SwiftUI

/// The room's "Play music" switch beside the microphone: opens your songs
/// (RoomMusicPickerSheet); while your music plays it is Stop. Off while
/// someone else plays (one at a time) or a song is loading. Members only:
/// the room shows it only when you can talk. Android twin:
/// ui/screens/groups/RoomMusicButton.kt.
struct RoomMusicButton: View {
    @ObservedObject private var music = GroupVoiceService.shared.music
    @State private var picking = false

    private var me: String { ConfigService.shared.activeAccountHexPubkey }

    var body: some View {
        Button {
            if music.isPlayingMine {
                Task { await music.stop() }
            } else {
                picking = true
            }
        } label: {
            Group {
                if case .loading = music.mine {
                    ProgressView()
                } else {
                    Image(systemName: music.isPlayingMine ? "stop.fill" : "music.note")
                        .font(.appSystem(size: 20, weight: .semibold))
                        .foregroundColor(music.isPlayingMine ? .white : .primary)
                }
            }
            .frame(width: 56, height: 56)
            .background(Circle().fill(music.isPlayingMine ? Color.green : Color.platformSecondaryGroupedBackground))
        }
        .buttonStyle(.plain)
        .disabled(!music.isPlayingMine && !music.canStart(me: me))
        .accessibilityLabel(music.isPlayingMine ? "Stop music" : "Play music")
        .accessibilityIdentifier("roomMusicButton")
        .help(music.isPlayingMine ? "Stop the music" : "Play one of your songs into the room")
        .sheet(isPresented: $picking) { RoomMusicPickerSheet() }
    }
}
