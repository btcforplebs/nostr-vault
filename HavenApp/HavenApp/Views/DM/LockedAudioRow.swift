import SwiftUI

/// An encrypted audio file in a message: the row of a plain one, whose play
/// button also fetches and opens it (`LockedAudio`). Never shows its link.
struct LockedAudioRow: View {
    let sealed: DMFile.Sealed
    @ObservedObject private var audio = LockedAudio.shared
    @State private var playing = false

    private var id: String { LockedAudio.id(sealed) }

    private var detail: String {
        guard let opening = audio.opening, opening.id == id else { return "Encrypted" }
        return opening.failed ? "Couldn't load. Tap to try again" : "Loading…"
    }

    var body: some View {
        MessageAudioFace(detail: detail, playing: playing, tint: .accentText, font: { .appSystem(size: $0, weight: $1) })
            .messageAudioRow(detail: detail, playing: playing) { audio.tap(sealed) }
            .followsPlayer(id: id, $playing)
    }
}

/// The locked audio files of one message, a row each.
struct LockedAudioRows: View {
    let links: [URL]

    var body: some View {
        ForEach(links, id: \.absoluteString) { url in
            if let sealed = DMFile.parseLink(url.absoluteString) { LockedAudioRow(sealed: sealed) }
        }
    }
}
