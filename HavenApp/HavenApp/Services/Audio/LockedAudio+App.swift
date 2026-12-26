import Combine
import Foundation

extension LockedAudio {
    /// The app's: opens through `DMFileTransfer`, plays on `MusicPlayerService`.
    static let shared: LockedAudio = {
        let player = MusicPlayerService.shared
        let audio = LockedAudio(player: Player(
            currentID: { player.current?.id },
            play: { id in
                player.play(tracks: [PlayerTrack(id: id, title: "Audio", artist: "Message", artworkURL: nil,
                                                 audioURL: URL(string: id), duration: nil)])
            },
            toggle: { player.togglePlayPause() }),
            open: { try await DMFileTransfer.openInMemory($0) })
        // A turn later: a new queue and its position arrive one after the other.
        watch = player.$queue.combineLatest(player.$index).receive(on: DispatchQueue.main)
            .sink { [weak audio] _ in MainActor.assumeIsolated { audio?.playerMoved() } }
        return audio
    }()

    private static var watch: AnyCancellable?
}
