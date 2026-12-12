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
        .background { NoteDetailPrewarm(nav: nav) }
    }
}

/// Builds one `NoteDetailView` off screen while the app is idle, once per
/// launch, so the first push doesn't pay SwiftUI's first-use costs (reflecting
/// the view's 44 stored property wrappers, instantiating its modifier chain's
/// types) on the main thread before the slide can start
/// (RESEARCH NV_APPLE_THREADED_OPEN_ANIMATION 2026-12-12).
///
/// The page is only *measured*: it is `ViewThatFits`' first choice, made too
/// big to ever fit, so the empty view after it is the one shown. A candidate
/// that doesn't fit is never on screen, so the page's `onAppear` and `.task`s
/// never run: no sockets, no fetches. iPhone only: that's where the slide
/// waits on it.
struct NoteDetailPrewarm: View {
    @MainActor private static var done = false
    /// Read only inside the task, so the stack's pushes don't redraw this.
    let nav: FeedNavPath
    @State private var note: FeedNote?

    var body: some View {
        Group {
            if let note {
                ViewThatFits {
                    NoteDetailView(note: note).frame(width: 4000, height: 4000)
                    Color.clear
                }
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .onAppear {
                    // Measured in this pass; drop it on the next turn.
                    DispatchQueue.main.async { self.note = nil }
                }
            }
        }
        .task {
            guard !Self.done, UIDevice.current.userInterfaceIdiom == .phone else { return }
            // Let launch and the feed's first flushes finish first.
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            var first = FeedService.shared.notes.first
            var tries = 0
            while first == nil, tries < 30, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                first = FeedService.shared.notes.first
                tries += 1
            }
            // A page already pushed has paid the cost; nothing to warm.
            guard !Self.done, !Task.isCancelled, nav.isAtRoot, let first else { return }
            Self.done = true
            note = first
        }
    }
}
#endif
