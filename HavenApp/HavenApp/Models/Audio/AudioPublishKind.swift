import Foundation

/// The three things the Audio sheet publishes (RESEARCH/NV_AUDIO_PUBLISH_UX_2026_12_06.md).
/// Android and web twins keep the same order.
enum AudioPublishKind: String, CaseIterable, Identifiable, Sendable {
    case song, album, episode

    var id: String { rawValue }

    var title: String {
        switch self {
        case .song: return "Song"
        case .album: return "Album"
        case .episode: return "Episode"
        }
    }

    /// Two or more files picked for a song make it an album.
    static func forPick(count: Int, current: AudioPublishKind) -> AudioPublishKind {
        current == .song && count > 1 ? .album : current
    }
}

/// What opened the sheet. Any entry point (the Podcasts tab, a show page,
/// later the Post hold menu) asks for one of these.
struct AudioPublishRequest: Identifiable, Equatable, Sendable {
    let id = UUID()
    /// nil: the kind used last.
    var kind: AudioPublishKind?
    /// Episode: this show (hex pubkey) is picked already.
    var show: String?
    /// Episode: open the new-show form first.
    var newShow = false
    /// Scroll to Yours.
    var yours = false

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}
