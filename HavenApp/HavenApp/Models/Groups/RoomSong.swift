import Foundation

/// A song "Play in room" can send (room music step 2): where its audio is,
/// and the `nv.nowplaying` link the room gets for it. A Nostr song's link is
/// its `nostr:naddr1…`; a Wavlake song's is its wavlake.com track page, which
/// the room draws as the Wavlake card. Nil for what can't go: a live stream,
/// a clip, a web page, a podcast episode, or no valid link.
///
/// Kept free of SwiftUI so `MediaLogicTests` can compile it. Android twin:
/// ui/screens/groups/RoomMusicChoices.kt.
struct RoomSong: Equatable, Sendable {
    let title: String
    let artist: String?
    let artworkURL: URL?
    /// The audio, best first; tried in order.
    let urls: [URL]
    /// What the room is told; always a valid RoomNowPlaying link.
    let link: String

    init?(title: String, artist: String?, artworkURL: URL?, urls: [URL], link: String?) {
        let urls = urls.filter { $0.isFileURL || $0.scheme == "https" || $0.scheme == "http" }
        guard !urls.isEmpty, let link, RoomNowPlaying.validLink(link) else { return nil }
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Song" : title
        self.artist = artist?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? artist : nil
        self.artworkURL = artworkURL
        self.urls = urls
        self.link = link
    }

    /// A Nostr song; `relays` give the naddr's hints.
    init?(_ track: NostrTrack, artist: String?, relays: [String]) {
        self.init(title: track.title, artist: artist ?? track.artist, artworkURL: track.artworkURL,
                  urls: [track.audioURL] + track.fallbacks,
                  link: SongShare.naddr(track, relays: relays).map { "nostr:" + $0 })
    }

    /// A Wavlake song.
    init?(_ track: WavlakeTrack) {
        self.init(title: track.title, artist: track.artist, artworkURL: track.artworkURL,
                  urls: track.audioURL.map { [$0] } ?? [], link: track.pageURL?.absoluteString)
    }

    /// The player's item, from its parts (PlayerTrack lives with the player).
    /// `nostrAddress`: its Nostr song, else `page` (a Wavlake page) or the
    /// audio's own https URL is the link.
    static func playerItem(title: String, artist: String?, artworkURL: URL?, audioURL: URL?,
                           isLive: Bool, isVideo: Bool, isEpisode: Bool, isWeb: Bool,
                           nostrAddress: String?, page: URL?, relays: [String]) -> RoomSong? {
        guard !isLive, !isVideo, !isEpisode, !isWeb, let audioURL,
              audioURL.scheme == "https" || audioURL.scheme == "http" else { return nil }
        let link: String?
        if let nostrAddress {
            link = SongShare.naddr(address: nostrAddress, relays: relays).map { "nostr:" + $0 }
        } else {
            link = (page ?? audioURL).absoluteString
        }
        return RoomSong(title: title, artist: artist, artworkURL: artworkURL, urls: [audioURL], link: link)
    }

    /// "Song · Artist", or just the song.
    var line: String { artist.map { "\(title) · \($0)" } ?? title }
}
