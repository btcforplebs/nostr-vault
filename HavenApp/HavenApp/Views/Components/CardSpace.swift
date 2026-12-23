import SwiftUI

/// Holds a card at its full height from the first frame, whatever it shows:
/// loading, loaded or failed. A card that grew or shrank when its content
/// arrived moved every post under it while someone was reading.
///
/// The height comes from the lines the card can show at most, measured in
/// their own fonts, so it follows the text size setting. The content is drawn
/// on top and never changes it.
struct CardSpace<Content: View>: View {
    let shape: CardShape
    /// The app's font for a size and weight (`Font.appSystem`); passed in so
    /// the unit tests can lay a card out without the app's settings.
    let font: (CGFloat, Font.Weight) -> Font
    var alignment: Alignment = .topLeading
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack {
            Color.clear.frame(height: shape.minHeight)
            VStack(alignment: .leading, spacing: shape.spacing) {
                ForEach(shape.lines.indices, id: \.self) { index in
                    let line = shape.lines[index]
                    // Real lines: `reservesSpace` came out 2 pt short of a
                    // two-line title at some sizes.
                    Text(verbatim: Array(repeating: "Ag", count: line.count).joined(separator: "\n"))
                        .font(font(line.size, line.weight))
                        .fixedSize()
                }
            }
        }
        .frame(maxWidth: .infinity)
        .hidden()
        .overlay(alignment: alignment) { content() }
    }
}

/// The most a card shows: its text lines, and the picture beside them.
struct CardShape {
    struct Line {
        let size: CGFloat
        let weight: Font.Weight
        var count = 1
    }

    /// The picture's height; the card is never shorter.
    var minHeight: CGFloat = 0
    let spacing: CGFloat
    let lines: [Line]

    /// A link preview: 72 pt picture, the site, a two-line title and a line of
    /// description. A one-line title leaves room for a second line of it.
    static let link = CardShape(minHeight: 72, spacing: 3, lines: [
        Line(size: 10, weight: .medium), Line(size: 13, weight: .semibold, count: 2), Line(size: 12, weight: .regular),
    ])
    /// A Wavlake song: 52 pt artwork, title, artist and "Wavlake".
    static let song = CardShape(minHeight: 52, spacing: 2, lines: [
        Line(size: 15, weight: .semibold), Line(size: 13, weight: .regular), Line(size: 11, weight: .semibold),
    ])
    /// Under a YouTube thumbnail: a two-line title and the channel.
    static let videoCaption = CardShape(spacing: 3, lines: [
        Line(size: 15, weight: .semibold, count: 2), Line(size: 12, weight: .regular),
    ])
    /// Under a live stream's picture: a two-line title and the host.
    static let streamCaption = CardShape(spacing: 4, lines: [
        Line(size: 14, weight: .bold, count: 2), Line(size: 11, weight: .regular),
    ])
    /// An invoice in a message, above its buttons: what it is, the amount, the time left, and two lines of what it is for.
    static let messageInvoice = CardShape(spacing: 2, lines: [
        Line(size: 11, weight: .semibold), Line(size: 20, weight: .bold), Line(size: 12, weight: .regular),
        Line(size: 13, weight: .regular, count: 2),
    ])
    /// An audio file in a message: its play button, "Audio" and where it is.
    static let messageAudio = CardShape(minHeight: 40, spacing: 2, lines: [
        Line(size: 14, weight: .semibold), Line(size: 12, weight: .regular),
    ])
    /// A post linked in a message: a 52 pt cover, what it is, a two-line title and one line under it.
    static let messageLink = CardShape(minHeight: 52, spacing: 3, lines: [
        Line(size: 11, weight: .semibold), Line(size: 14, weight: .semibold, count: 2), Line(size: 12, weight: .regular),
    ])
}
