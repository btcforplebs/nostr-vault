import SwiftUI

/// The room's "Play music" switch beside the microphone: minimises the room
/// and opens the Audio tab on Music, where every song and the player have
/// "Play in room" (PlayInRoomButton); while your music plays it is Stop. Off
/// while someone else plays (one at a time). Members only: the room shows it
/// only when you can talk. Android twin: ui/screens/groups/RoomMusicRow.kt.
struct RoomMusicButton: View {
    /// Minimises the room, so the Audio tab shows.
    var minimise: () -> Void = {}
    @ObservedObject private var music = GroupVoiceService.shared.music

    private var me: String { ConfigService.shared.activeAccountHexPubkey }

    var body: some View {
        Button {
            if music.isPlayingMine {
                Task { await music.stop() }
            } else {
                minimise()
                Self.openAudio()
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
        .help(music.isPlayingMine ? "Stop the music" : "Pick a song in Audio to play into the room")
    }

    /// The Feed tab on Audio › Music, as the tab bar would show it.
    static func openAudio() {
        AudioTabState.shared.tab = .music
        if FeedService.shared.feedMode != .music { FeedService.shared.switchMode(.music) }
        NotificationCenter.default.post(name: .havenOpenFeed, object: nil)
    }
}
