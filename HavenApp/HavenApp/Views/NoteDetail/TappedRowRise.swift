import SwiftUI

/// A tapped row becoming the note the thread page is about. The row and the
/// main note are different views in different places of the page, so a row
/// writes down where it is (`threadRow`), and the main note starts there, at
/// the row's height, and rises to its place on the tap's spring.
extension View {
    /// One tappable row of the thread page. Put it inside a stack that
    /// carries `.transition(.threadRow)`, or that sits in one: a transition
    /// reaches what a view contains, not the view's own modifiers.
    func threadRow(_ noteId: String, in frames: OpenMorphFrames) -> some View {
        modifier(ThreadRow(noteId: noteId, frames: frames))
    }

    /// The main note, from where its row was.
    func risesFromRow(_ noteId: String, in frames: OpenMorphFrames) -> some View {
        modifier(TappedRowRise(start: frames.starts[noteId]?.row))
    }

    /// The main note's card (Settings, Posts: Carded), as tall as the tapped
    /// row at the start and growing to its own height.
    func mainNoteCard(_ noteId: String, in frames: OpenMorphFrames) -> some View {
        modifier(MainNoteCard(startHeight: frames.starts[noteId]?.row?.height ?? 0))
    }

    /// The same growth for the main note drawn flat (Uncarded).
    func mainNoteFlat(_ noteId: String, in frames: OpenMorphFrames) -> some View {
        modifier(MainNoteFlat(startHeight: frames.starts[noteId]?.row?.height ?? 0))
    }
}

extension AnyTransition {
    /// Rows of the thread page: they fade, and the tapped one knows it left.
    static var threadRow: AnyTransition { .opacity.combined(with: .openProgress) }
}

private struct ThreadRow: ViewModifier {
    let noteId: String
    let frames: OpenMorphFrames
    @Environment(\.openProgress) private var progress

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .named(NoteDetailView.contentSpace))
            } action: { frames.write($0, \.row, of: noteId) }
            // The tapped row is the main note now: gone at once, or it is
            // seen a second time further down while it fades.
            .opacity(progress < 1 && frames.tappedId == noteId ? 0 : 1)
    }
}

private struct TappedRowRise: ViewModifier {
    let start: CGRect?
    @Environment(\.openProgress) private var progress

    func body(content: Content) -> some View {
        let progress = progress, start = start, still = Motion.isReduced
        content.visualEffect { content, proxy in
            let end = proxy.frame(in: .named(NoteDetailView.contentSpace))
            let from = still ? nil : start
            return content.offset(OpenMorphMath.offset(from: CGPoint(x: from?.minX ?? end.minX, y: from?.minY ?? end.minY),
                                                       to: CGPoint(x: end.minX, y: end.minY), progress: progress))
        }
    }
}

private struct MainNoteCard: ViewModifier {
    let startHeight: CGFloat
    @Environment(\.openProgress) private var progress

    func body(content: Content) -> some View {
        let shape = GrowingCard(progress: Motion.isReduced ? 1 : progress, startHeight: startHeight, cornerRadius: 12)
        content
            .padding(14)
            .background(
                ZStack {
                    Color.platformSecondaryGroupedBackground
                    Color.havenPurple.opacity(0.015)
                }
            )
            .clipShape(shape)
            .overlay(shape.stroke(Color.havenPurple, lineWidth: 2.0))
            .shadow(color: Color.havenPurple.opacity(0.35), radius: 8)
    }
}

private struct MainNoteFlat: ViewModifier {
    let startHeight: CGFloat
    @Environment(\.openProgress) private var progress

    func body(content: Content) -> some View {
        let done = progress >= 1 || Motion.isReduced
        content
            .uncardedPostSurface(isFocused: true)
            // Cut only on the way: at rest a zap's burst may pass the edge.
            .mask {
                GrowingCard(progress: done ? 1 : progress, startHeight: startHeight, cornerRadius: 0)
                    .padding(done ? -200 : 0)
            }
    }
}

/// The card's outline on its way from the row's height to its own.
private struct GrowingCard: Shape {
    let progress: Double
    let startHeight: CGFloat
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let height = OpenMorphMath.height(from: startHeight, to: rect.height, progress: progress)
        return RoundedRectangle(cornerRadius: cornerRadius)
            .path(in: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: height))
    }
}
