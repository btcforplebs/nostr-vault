import SwiftUI

/// Keeps a profile that sits at its top showing its newest post.
///
/// A reopened profile draws the last visit's posts at once, and newer posts
/// then sort in above them. The scroll anchor that holds the post you are
/// reading in place (`scrollPosition(id:)`) also held the last visit's top
/// post where it was, so the newer posts sat above it, out of sight. While
/// the page is at its top, it now goes back there when the first post
/// changes. Once you have scrolled away, the anchor holds as before.
struct ProfileTopHold: ViewModifier {
    @Binding var scrolledNoteID: String?
    let firstNoteID: String?
    let topID: String
    let proxy: ScrollViewProxy

    func body(content: Content) -> some View {
        if #available(iOS 18.0, macOS 15.0, *) {
            content.modifier(Tracking(scrolledNoteID: $scrolledNoteID, firstNoteID: firstNoteID,
                                      topID: topID, proxy: proxy))
        } else {
            content
        }
    }

    @available(iOS 18.0, macOS 15.0, *)
    private struct Tracking: ViewModifier {
        @Binding var scrolledNoteID: String?
        let firstNoteID: String?
        let topID: String
        let proxy: ScrollViewProxy

        /// Plain class in `@State`: written on every scroll frame without
        /// redrawing the page.
        private final class Tracker {
            var atTop = true
            var phase: ScrollPhase = .idle
        }
        @State private var tracker = Tracker()

        func body(content: Content) -> some View {
            content
                .onScrollPhaseChange { _, phase in tracker.phase = phase }
                .onScrollGeometryChange(for: Bool.self) { geo in
                    geo.contentOffset.y + geo.contentInsets.top <= 10
                } action: { _, atTop in
                    // Only your own scrolling moves the page off its top.
                    // The anchor's shift as posts land comes with the scroll
                    // idle, and must not count as you leaving the top.
                    if tracker.phase != .idle || atTop { tracker.atTop = atTop }
                }
                .onChange(of: firstNoteID) { _, _ in
                    guard tracker.atTop else { return }
                    scrolledNoteID = nil
                    var instant = Transaction()
                    instant.disablesAnimations = true
                    withTransaction(instant) { proxy.scrollTo(topID, anchor: .top) }
                }
        }
    }
}
