import Foundation

/// Episodes go into the app's one player (B2's `MusicPlayerService`), as
/// `.episode` items: back 15 / forward 30, speed and resume come from there.
extension PlayerTrack {
    init(_ episode: PodcastEpisodeRef) {
        self.init(id: episode.playerID, title: episode.title, artist: episode.showTitle,
                  artworkURL: episode.artworkURL, audioURL: episode.audioURL, duration: episode.duration,
                  pageURL: episode.link.flatMap(URL.init(string:)),
                  source: .episode(guid: episode.playKey), podcast: PlayerPodcast(episode))
    }
}

@MainActor
enum PodcastPlayback {
    static func isCurrent(_ episode: PodcastEpisodeRef) -> Bool {
        MusicPlayerService.shared.current?.id == episode.playerID
    }

    /// Plays `episode`, or pauses / resumes it when it is the one loaded.
    static func toggle(_ episode: PodcastEpisodeRef) {
        let player = MusicPlayerService.shared
        if isCurrent(episode) {
            player.togglePlayPause()
        } else {
            player.play(tracks: [PlayerTrack(episode)])
        }
    }
}
