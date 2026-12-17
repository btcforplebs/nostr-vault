import SwiftUI

/// "Play in room" (room music step 2): on every Audio song row and in the
/// full player, shown only while you are in a voice room and may talk, and
/// nobody else's song is on. A tap plays `song` into your microphone track
/// and tells the room (RoomMusic, `nv.nowplaying`); on the song you are
/// playing it reads "In room" and a tap stops it. A normal tap or Play is
/// untouched: it still loads paused while the room is live. `song` is only
/// built while the button can show. Android twin:
/// ui/screens/groups/PlayInRoomButton.kt.
struct PlayInRoomButton: View {
    let song: () -> RoomSong?
    /// The player's wider chip, else the rows' small pill.
    var chip = false
    @ObservedObject private var music = GroupVoiceService.shared.music

    private var me: String { ConfigService.shared.activeAccountHexPubkey }

    var body: some View {
        if music.canPlay, let song = song() {
            let current = music.mine.song?.link == song.link
            if current || music.canStart(me: me) {
                button(song, current: current)
            }
        }
    }

    private func button(_ song: RoomSong, current: Bool) -> some View {
        let loading = current && !music.isPlayingMine
        return Button {
            if current {
                Task { await music.stop() }
            } else {
                Task { await music.play(song, me: me) }
            }
        } label: {
            HStack(spacing: 4) {
                if loading {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: current ? "music.note" : "play.fill")
                }
                Text(chip ? (current ? "Stop in room" : "Play in room") : (current ? "In room" : "Room"))
            }
            .font(.appSystem(size: chip ? 14 : 11, weight: .semibold))
            .foregroundColor(current ? .white : .accentText)
            .padding(.horizontal, chip ? 14 : 8)
            .padding(.vertical, chip ? 8 : 4)
            .background(Capsule().fill(current ? Color.havenPurple : Color.clear))
            .overlay(Capsule().strokeBorder(Color.accentText, lineWidth: current ? 0 : 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(current ? "Stop playing in the voice room" : "Play \(song.title) in the voice room")
        .accessibilityIdentifier(chip ? "playInRoomChip" : "playInRoom")
        .help(current ? "Stop playing it in the voice room" : "Play it in the voice room")
    }
}
