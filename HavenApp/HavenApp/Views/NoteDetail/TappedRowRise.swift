import SwiftUI

/// A tapped row becoming the note the thread page is about. The row and the
/// main note are different views in different places of the page, so a row
/// writes down where it is (`threadRow`), and the main note starts there, at
/// the row's height, and rises to its place on the tap's spring.
extension View {
    /// One tappable row of the thread page. Put it inside a stack that
    /// carries `.transition(.threadRow)`, or that sits in one: a transition
    /// reaches what a view contains, not the view's own modifiers.
    func threadRow(_ noteId: String, in frames: TappedRowFrames) -> some View {
        modifier(ThreadRow(noteId: noteId, frames: frames))
    }

    /// The main note, from where its row was.
    func risesFromRow(_ noteId: String, in frames: TappedRowFrames) -> some View {
        modifier(TappedRowRise(start: frames.starts[noteId]))
    }

    /// The main note's card (Settings, Posts: Carded), as tall as the tapped
    /// row at the start and growing to its own height.
    func mainNoteCard(_ noteId: String, in frames: TappedRowFrames) -> some View {
        modifier(MainNoteCard(startHeight: frames.starts[noteId]?.height ?? 0))
    }

    /// The same growth for the main note drawn flat (Uncarded).
    func mainNoteFlat(_ noteId: String, in frames: TappedRowFrames) -> some View {
        modifier(MainNoteFlat(startHeight: frames.starts[noteId]?.height ?? 0))
    }
}

extension View {
    /// Around one of the page's two lists, outside anything lazy.
    func holdSection(_ section: ReadingHold.Section, _ hold: ReadingHold) -> some View {
        coordinateSpace(.named(section))
            .environment(\.holdSection, section)
            .onGeometryChange(for: CGFloat.self) {
                $0.frame(in: .named(NoteDetailView.contentSpace)).minY
            } action: { hold.sectionMoved(section, to: $0) }
    }
}

extension AnyTransition {
    /// Rows of the thread page: they take turns, and the tapped one knows it left.
    static var threadRow: AnyTransition { .takeTurns.combined(with: .openDeparture) }
}

private struct ThreadRow: ViewModifier {
    let noteId: String
    let frames: TappedRowFrames
    @Environment(\.openDeparture) private var departure
    @Environment(\.readingHold) private var hold
    @Environment(\.holdSection) private var list
    @State private var token = ReadingHold.Token()

    func body(content: Content) -> some View {
        let section = list.map { NamedCoordinateSpace.named($0) }
        content
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .named(NoteDetailView.contentSpace))
            } action: { frames.write($0, of: noteId) }
            .onGeometryChange(for: CGRect.self) {
                section.map($0.frame(in:)) ?? .zero
            } action: {
                if let list { hold?.rowMoved(noteId, to: $0, in: list, token: token) }
            }
            .onAppear { hold?.rowIsBack(noteId, token: token) }
            .onDisappear { hold?.rowGone(noteId, token: token) }
            // The tapped row is the main note now: gone at once, or it is
            // seen a second time further down while it fades.
            .animation(nil) { $0.opacity(departure < 1 && frames.tappedId == noteId ? 0 : 1) }
    }
}

private struct TappedRowRise: ViewModifier {
    let start: CGRect?
    @Environment(\.openArrival) private var progress

    func body(content: Content) -> some View {
        let progress = progress, start = start, still = Motion.isReduced
        content.visualEffect { content, proxy in
            let end = proxy.frame(in: .named(NoteDetailView.contentSpace))
            let from = still ? nil : start
            // Up or down only: the words keep their column.
            return content.offset(y: OpenSwapMath.rise(from: from?.minY ?? end.minY, to: end.minY, progress: progress))
        }
    }
}

private struct MainNoteCard: ViewModifier {
    let startHeight: CGFloat
    @Environment(\.openArrival) private var progress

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
    @Environment(\.openArrival) private var progress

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
        let height = OpenSwapMath.height(from: startHeight, to: rect.height, progress: progress)
        return RoundedRectangle(cornerRadius: cornerRadius)
            .path(in: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: height))
    }
}
