import Combine
import SwiftUI

/// An audio file linked in a message, on the app's one player like one in a
/// post (`FeedAudioCard`). Nothing of it loads before the tap.
struct MessageAudioRow: View {
    let url: String
    @State private var playing = false

    private var host: String { URL(string: url)?.host ?? "" }

    var body: some View {
        MessageAudioFace(detail: host, playing: playing, tint: .accentText, font: { .appSystem(size: $0, weight: $1) })
            .messageAudioRow(detail: host, playing: playing, tap: tap)
            .followsPlayer(id: url, $playing)
    }

    /// The same id as the feed's card, so the two show the same sound playing.
    /// The file's name, which the sender picked, stays off the lock screen.
    private func tap() {
        let player = MusicPlayerService.shared
        guard player.current?.id != url else { return player.togglePlayPause() }
        guard let link = URL(string: url) else { return }
        player.play(tracks: [PlayerTrack(id: url, title: "Audio", artist: host, artworkURL: nil, audioURL: link, duration: nil)])
    }
}

extension View {
    /// The row around a `MessageAudioFace`: its box, its tap and what VoiceOver says.
    func messageAudioRow(detail: String, playing: Bool, tap: @escaping () -> Void) -> some View {
        padding(10)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.platformTertiaryGroupedBackground))
            .contentShape(RoundedRectangle(cornerRadius: 12))
            .onTapGesture(perform: tap)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Audio, " + detail)
            .accessibilityHint(playing ? "Pauses" : "Plays")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, tap)
    }

    /// Keeps `playing` true while the player plays `id`. The player itself
    /// publishes twice a second; a row only hears about start, stop and change.
    func followsPlayer(id: String?, _ playing: Binding<Bool>) -> some View {
        onReceive(MusicPlayerService.playingID) { now in
            let on = id != nil && now == id
            if playing.wrappedValue != on { playing.wrappedValue = on }
        }
    }
}

extension MusicPlayerService {
    /// The id of what is playing now; nil while paused.
    static let playingID: AnyPublisher<String?, Never> = shared.$isPlaying
        .combineLatest(shared.$queue, shared.$index)
        .map { playing, queue, index in playing && queue.indices.contains(index) ? queue[index].id : nil }
        .removeDuplicates()
        .eraseToAnyPublisher()
}
