import SwiftUI
import Observation

/// The Feed tab's navigation path, held outside `FeedView`.
///
/// As `@State` on `FeedView`, every push re-ran the whole feed's body and
/// rebuilt every card's input before the thread page could start to slide
/// (42-67 ms; RESEARCH NV_THREADED_TAP_ANIMATION 2026-12-11). Now only
/// `FeedNavStack` reads `path`. Views that only care whether a page is pushed
/// read `isAtRoot`, which changes on the first push and the last pop.
@MainActor @Observable
final class FeedNavPath {
    var path = NavigationPath() {
        didSet {
            // A page pushed: the feed holds its next flush until it has slid in.
            if path.count > oldValue.count, BelowTheSlide.waits { FeedPublishHold.hold() }
            let atRoot = path.isEmpty
            if atRoot != isAtRoot { isAtRoot = atRoot }
        }
    }

    /// Nothing pushed: the feed itself is on screen.
    private(set) var isAtRoot = true

    /// Built once, so the stack's environment doesn't change on each push.
    @ObservationIgnored
    private(set) lazy var pushNoteAction = PushNoteAction(stack: "feed") { [weak self] id in
        self?.path.pushNote(id: id)
    }
}

#if os(iOS)
/// The Feed's `NavigationStack`: the one view that observes the path, so a
/// push redraws this wrapper and the pushed page, not the feed under it.
struct FeedNavStack<Root: View, Pill: View>: View {
    @Bindable var nav: FeedNavPath
    let root: Root
    /// Over the stack, not in the feed: the navigation bar would take its
    /// taps. Only while the feed itself is showing.
    let pill: Pill

    var body: some View {
        NavigationStack(path: $nav.path) {
            root
                .navigationDestination(for: FeedNote.self) { note in
                    NoteDetailView(note: note)
                }
                .navigationDestination(for: ArticleRoute.self) { route in
                    ArticleReaderView(note: route.note)
                }
                .navigationDestination(for: NotificationNoteRoute.self) { route in
                    NoteDetailViewWrapper(noteId: route.id, pushed: true)
                }
        }
        .environment(\.pushNoteID, nav.pushNoteAction)
        .overlay(alignment: .top) {
            if nav.isAtRoot { pill }
        }
    }
}
#endif
