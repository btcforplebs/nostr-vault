import SwiftUI
#if os(macOS)
import AppKit

/// Draws the main window's content only while the window is open. AppKit
/// keeps a closed window's hosting view alive, and whatever was on screen at
/// close kept animating in it: the Vault dashboard's status halo, Media's
/// loaders. That cost ~27-32 % CPU for as long as the app stayed in the menu
/// bar (Mac perf review 2026-11-28 #1). The open tab is kept, so the window
/// comes back where it was (`MacWindow.pendingTab`).
struct MacWindowOpenGate<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @State private var open = true

    var body: some View {
        ZStack {
            if open { content() } else { Color.clear }
        }
        .background { WindowOpenReader(open: $open) }
        // A closed window keeps no Feed rows in memory; the next visit to
        // Feed builds them again (Tron, #3391 review).
        .onChange(of: open) { _, isOpen in
            if !isOpen { FeedScreenWatch.macWindow.rowStore.reset() }
        }
    }
}

extension MacWindow {
    /// Posted just before the main window is shown again, so a gate whose
    /// window was closed puts its content back first. Key and occlusion
    /// changes alone miss a window ordered front while the screen is locked
    /// or the app can't take focus.
    static let willShowMain = Notification.Name("MacWindow.willShowMain")

    /// The window's content goes when it closes: it comes back on `tab`
    /// unless something asks for another first. A helper, not inline in
    /// `MenuBarView.onDisappear`: inline, that body no longer type-checks in
    /// reasonable time in Release.
    @MainActor static func keepTab(_ tab: MenuBarView.Tab) {
        if pendingTab == nil { pendingTab = tab }
    }
}

/// Follows the window this view sits in: closed when it closes, open again
/// when AppKit shows it.
private struct WindowOpenReader: NSViewRepresentable {
    @Binding var open: Bool

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.changed = { value in
            if open != value { open = value }
        }
        return view
    }

    func updateNSView(_ nsView: ReaderView, context: Context) {}

    final class ReaderView: NSView {
        var changed: ((Bool) -> Void)?
        private var tokens: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            tokens.forEach(NotificationCenter.default.removeObserver)
            tokens = []
            guard let window else { return }
            let center = NotificationCenter.default
            tokens.append(center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.changed?(false) }
            })
            // A closed Window scene is shown again by ordering the same NSWindow front.
            tokens.append(center.addObserver(forName: MacWindow.willShowMain, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.changed?(true) }
            })
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification] {
                tokens.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
                    MainActor.assumeIsolated {
                        guard let window = note.object as? NSWindow, window.isVisible else { return }
                        self?.changed?(true)
                    }
                })
            }
        }

        deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
    }
}
#endif
