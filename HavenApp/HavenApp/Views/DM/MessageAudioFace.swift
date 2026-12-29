import SwiftUI

/// What an audio row in a message shows, at one height (`CardShape.messageAudio`).
/// Draws only what it is given: how long the sound is isn't known before it plays.
struct MessageAudioFace: View {
    /// The site it is on, or how opening it is going.
    let detail: String
    let playing: Bool
    let tint: Color
    let font: (CGFloat, Font.Weight) -> Font

    var body: some View {
        CardSpace(shape: .messageAudio, font: font, alignment: .leading) {
            HStack(spacing: 10) {
                MessagePlayGlyph(playing: playing, tint: tint)
                VStack(alignment: .leading, spacing: CardShape.messageAudio.spacing) {
                    Text("Audio").font(font(14, .semibold)).foregroundColor(.primary).lineLimit(1)
                    Text(detail).font(font(12, .regular)).foregroundColor(.secondary).lineLimit(1)
                }
            }
        }
    }
}

/// Play or pause, the same size on a row and on a song's card.
struct MessagePlayGlyph: View {
    let playing: Bool
    let tint: Color

    var body: some View {
        Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill")
            .resizable()
            .frame(width: 36, height: 36)
            .foregroundColor(tint)
            .frame(width: 40, height: 40)
    }
}
