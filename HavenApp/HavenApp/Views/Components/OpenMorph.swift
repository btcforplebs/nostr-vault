import SwiftUI

/// A short line opening into its full post: the text grows from the line's
/// size and the picture grows out of the line's small one, both to their
/// final place, on the tap's own spring (Logen 12-22: no snap, no swap).
///
/// The line and the post are two different views, so each marks its text and
/// its picture (`morphsLineText`, `morphsPostText` and so on). A line writes down where its
/// two sit; the post's start from there. Only drawing is moved and scaled:
/// the post is laid out once, at its final size, so nothing resizes on the
/// way. `matchedGeometryEffect` was tried first: on the thread page it
/// started a tapped reply from where its row sits in the *new* layout,
/// a screen away from the finger.
struct OpenMorph: Equatable {
    /// Around one line, and around the post it opens into: the space both
    /// measure their text and picture in.
    static let space = "openMorph"

    let frames: OpenMorphFrames
    let noteId: String
    /// The line's own text size; the post reads it from `frames`.
    var lineTextSize: CGFloat?
    /// The post opens in the line's own place, so the two fade into each
    /// other. On the thread page the post's card covers the line instead, and
    /// its text is there from the first frame.
    var inPlace = true

    static func == (lhs: OpenMorph, rhs: OpenMorph) -> Bool {
        lhs.frames === rhs.frames && lhs.noteId == rhs.noteId
            && lhs.lineTextSize == rhs.lineTextSize && lhs.inPlace == rhs.inPlace
    }
}

/// Where each line's text and picture are drawn, and on the thread page each
/// row. A plain class, so writing it redraws nothing.
final class OpenMorphFrames {
    struct Start {
        var text: CGRect?
        var textSize: CGFloat?
        var picture: CGRect?
        var row: CGRect?
    }

    /// The lines as they are now. A line on its way out still writes here,
    /// from the layout it is leaving for, so nothing starts from these.
    private var live: [String: Start] = [:]
    /// The tapped lines as they were under the finger.
    private(set) var starts: [String: Start] = [:]
    /// The last line tapped.
    private(set) var tappedId: String?

    /// Call when a line is tapped, before anything changes. `asLine` false:
    /// a full row, whose text and picture already have their size.
    func tapped(_ noteId: String, asLine: Bool = true) {
        starts[noteId] = asLine ? live[noteId] : Start(row: live[noteId]?.row)
        tappedId = noteId
    }

    /// The post comes back without a tap on its line: it starts from nowhere.
    func forget(_ noteId: String) {
        starts[noteId] = nil
        tappedId = nil
    }

    func write(_ frame: CGRect, _ part: WritableKeyPath<Start, CGRect?>, of noteId: String, textSize: CGFloat? = nil) {
        live[noteId, default: Start()][keyPath: part] = frame
        if let textSize { live[noteId]?.textSize = textSize }
    }
}

private struct OpenMorphKey: EnvironmentKey {
    static let defaultValue: OpenMorph? = nil
}

private struct OpenProgressKey: EnvironmentKey {
    static let defaultValue: Double = 1
}

extension EnvironmentValues {
    /// Set around a line and the post it opens into; nil anywhere else, where
    /// the marks below do nothing.
    var openMorph: OpenMorph? {
        get { self[OpenMorphKey.self] }
        set { self[OpenMorphKey.self] = newValue }
    }

    /// How far this side of the swap has arrived: 1 at rest, 0 when gone.
    var openProgress: Double {
        get { self[OpenProgressKey.self] }
        set { self[OpenProgressKey.self] = newValue }
    }
}

extension AnyTransition {
    /// Carries the transaction's own animation down to the marks, both ways.
    /// It draws nothing itself, and keeps a leaving view until the spring ends.
    static var openProgress: AnyTransition {
        .modifier(active: OpenProgress(value: 0), identity: OpenProgress(value: 1))
    }
}

private struct OpenProgress: ViewModifier, Animatable {
    var value: Double
    var animatableData: Double {
        get { value }
        set { value = newValue }
    }
    /// A row can leave on its own, or with the list it is in.
    @Environment(\.openProgress) private var outer
    func body(content: Content) -> some View {
        content.environment(\.openProgress, value * outer)
    }
}

extension View {
    /// A line's body text.
    func morphsLineText() -> some View { modifier(LineMark(part: \.text)) }
    /// A line's small picture, as drawn, not the square it sits in.
    func morphsLinePicture() -> some View { modifier(LineMark(part: \.picture, fade: 8)) }
    /// The body text of the post a line opens into, at its own text `size`.
    func morphsPostText(size: CGFloat) -> some View { modifier(PostText(size: size)) }
    /// The post's picture, or its carousel.
    func morphsPostPicture() -> some View { modifier(PostPicture()) }
}

/// The line's half: writes down where it is, and fades out of the way.
private struct LineMark: ViewModifier {
    let part: WritableKeyPath<OpenMorphFrames.Start, CGRect?>
    /// How many times faster than the move it goes. The picture leaves almost
    /// at once: the post's, the same one, already sits on it.
    var fade: Double = 3
    @Environment(\.openMorph) private var morph
    @Environment(\.openProgress) private var progress

    func body(content: Content) -> some View {
        if let morph {
            content
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .named(OpenMorph.space))
                } action: { morph.frames.write($0, part, of: morph.noteId, textSize: morph.lineTextSize) }
                .opacity(Motion.isReduced || !morph.inPlace ? 1 : OpenMorphMath.lineOpacity(progress: progress, fade: fade))
        } else {
            content
        }
    }
}

private struct PostText: ViewModifier {
    let size: CGFloat
    @Environment(\.openMorph) private var morph
    @Environment(\.openProgress) private var progress

    func body(content: Content) -> some View {
        if let morph, !Motion.isReduced, let start = morph.frames.starts[morph.noteId], let text = start.text {
            let progress = progress
            let scale = OpenMorphMath.textScale(line: start.textSize ?? size, post: size, progress: progress)
            content
                .opacity(morph.inPlace ? OpenMorphMath.postOpacity(progress: progress) : 1)
                .visualEffect { content, proxy in
                    let end = proxy.frame(in: .named(OpenMorph.space))
                    return content
                        .scaleEffect(scale, anchor: .topLeading)
                        .offset(OpenMorphMath.offset(from: CGPoint(x: text.minX, y: text.minY),
                                                     to: CGPoint(x: end.minX, y: end.minY), progress: progress))
                }
        } else {
            content
        }
    }
}

/// Not faded: it is the same picture as the line's, starting at its size and
/// place, so the line's can leave without anyone seeing a swap.
private struct PostPicture: ViewModifier {
    @Environment(\.openMorph) private var morph
    @Environment(\.openProgress) private var progress

    func body(content: Content) -> some View {
        if let morph, !Motion.isReduced, let start = morph.frames.starts[morph.noteId]?.picture {
            let progress = progress
            content.visualEffect { content, proxy in
                let end = proxy.frame(in: .named(OpenMorph.space))
                return content
                    .scaleEffect(OpenMorphMath.pictureScale(from: start.size, to: end.size, progress: progress))
                    .offset(OpenMorphMath.offset(from: CGPoint(x: start.midX, y: start.midY),
                                                 to: CGPoint(x: end.midX, y: end.midY), progress: progress))
            }
        } else {
            content
        }
    }
}
