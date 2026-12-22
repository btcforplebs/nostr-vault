import SwiftUI

/// One caption on a meme. Every measure is a fraction of the picture's width
/// or height, so the box sits in the same place on the phone-sized editor and
/// in the full-size PNG.
struct MemeTextBox: Identifiable, Equatable {
    let id = UUID()
    var text: String = ""
    /// Centre of the box, 0...1 across and down the picture.
    var center: CGPoint
    /// Width the text wraps at, as a fraction of the picture's width.
    var width: CGFloat = 0.9
    /// Font size as a fraction of the picture's width.
    var fontSize: CGFloat = 0.1
    /// When the caption shows on an animated GIF, as fractions (0...1) of
    /// the GIF's running time. A still picture ignores them.
    var showFrom: Double = 0
    var showTo: Double = 1

    static let minWidth: CGFloat = 0.2
    static let maxWidth: CGFloat = 1.0
    static let minFontSize: CGFloat = 0.03
    static let maxFontSize: CGFloat = 0.3

    /// The boxes a fresh template starts with: top and bottom, the classic
    /// layout, and a middle one for templates made for three or more.
    static func starting(count: Int) -> [MemeTextBox] {
        switch count {
        case ...1: return [MemeTextBox(center: CGPoint(x: 0.5, y: 0.12))]
        case 2: return [MemeTextBox(center: CGPoint(x: 0.5, y: 0.12)),
                        MemeTextBox(center: CGPoint(x: 0.5, y: 0.88))]
        default: return [MemeTextBox(center: CGPoint(x: 0.5, y: 0.12)),
                         MemeTextBox(center: CGPoint(x: 0.5, y: 0.5)),
                         MemeTextBox(center: CGPoint(x: 0.5, y: 0.88))]
        }
    }

    /// Scales the box by `factor` (a pinch or the corner handle), keeping
    /// the text the same shape inside it.
    mutating func scale(by factor: CGFloat, from start: MemeTextBox) {
        let f = max(0.1, factor)
        width = min(Self.maxWidth, max(Self.minWidth, start.width * f))
        fontSize = min(Self.maxFontSize, max(Self.minFontSize, start.fontSize * f))
    }

    /// Smallest gap between show-from and show-to: about one frame.
    static let minShowSpan: Double = 0.02

    /// Whether the caption is on screen at `progress` (0...1) through a GIF.
    /// The end is inclusive only at the very end, so a range that stops at
    /// one frame's start never also shows on that frame.
    func isShown(at progress: Double) -> Bool {
        progress >= showFrom && (progress < showTo || showTo >= 1)
    }

    /// Whether the caption is on during a frame that covers `span` of the
    /// running time: any overlap counts, so a short caption is never lost
    /// on a long (or thinned) frame. The preview and the export both use it.
    func isShown(during span: ClosedRange<Double>) -> Bool {
        showFrom < span.upperBound && (showTo > span.lowerBound || showTo >= 1)
            || (span.lowerBound == span.upperBound && isShown(at: span.lowerBound))
    }

    mutating func setShowFrom(_ value: Double) {
        showFrom = min(max(0, value), showTo - Self.minShowSpan)
    }

    mutating func setShowTo(_ value: Double) {
        showTo = max(min(1, value), showFrom + Self.minShowSpan)
    }

    mutating func move(to point: CGPoint) {
        center = CGPoint(x: min(1, max(0, point.x)), y: min(1, max(0, point.y)))
    }
}

/// Classic meme lettering: Anton capitals (`MemeFont`), white with a black
/// outline, centred. The same view draws the editor and the exported PNG.
struct MemeCaptionText: View {
    let text: String
    /// In points of whatever canvas this is drawn on.
    let fontSize: CGFloat
    let width: CGFloat
    var placeholder: String? = nil

    var body: some View {
        let shown = text.isEmpty ? (placeholder ?? "") : text.uppercased()
        // About the weight of the classic Impact outline.
        let stroke = max(1, fontSize * 0.08)
        let label = Text(shown)
            // Anton is set with tall line gaps; tight leading stacks lines
            // as meme captions do (a negative lineSpacing is ignored).
            .font(MemeFont.font(size: fontSize).leading(.tight))
            .multilineTextAlignment(.center)
        ZStack {
            // The outline: the text drawn in black around the white copy.
            ForEach(0..<16, id: \.self) { i in
                let angle = Double(i) * .pi / 8
                label
                    .foregroundColor(.black)
                    .offset(x: cos(angle) * stroke, y: sin(angle) * stroke)
            }
            label.foregroundColor(text.isEmpty ? .white.opacity(0.55) : .white)
        }
        .frame(width: width)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityHidden(true)
    }
}
