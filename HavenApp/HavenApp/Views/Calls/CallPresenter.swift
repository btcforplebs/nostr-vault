import SwiftUI
import Combine

/// Shows the call above everything in its own window, so no screen has to
/// host it: a window over the app on iPhone/iPad (shrunk to the bar when
/// minimised), a floating panel on the Mac (closing it ends the call).
@MainActor
final class CallPresenter: ObservableObject {
    static let shared = CallPresenter()

    @Published private(set) var isMinimized = false
    private var cancellable: AnyCancellable?

    #if os(iOS)
    let canMinimize = true
    private var window: UIWindow?
    #else
    let canMinimize = false
    private var panel: NSPanel?
    private var closeDelegate: PanelCloseDelegate?
    #endif

    /// Starts following the call's phase. Called once calls are on.
    func install() {
        guard cancellable == nil else { return }
        cancellable = CallService.shared.$phase
            .receive(on: DispatchQueue.main)
            .sink { [weak self] phase in self?.update(phase) }
    }

    func setMinimized(_ minimized: Bool) {
        isMinimized = minimized
        #if os(iOS)
        layoutWindow()
        #endif
    }

    private func update(_ phase: CallPhase) {
        if phase == .idle {
            isMinimized = false
            hide()
        } else {
            // A new ring always shows full size.
            if phase == .incoming { isMinimized = false }
            show()
        }
    }

    #if os(iOS)
    private func show() {
        if window == nil {
            guard let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive })
                ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
            let window = UIWindow(windowScene: scene)
            window.windowLevel = .alert + 1
            let host = UIHostingController(rootView: CallOverlayView())
            host.view.backgroundColor = .clear
            window.rootViewController = host
            window.backgroundColor = .clear
            self.window = window
        }
        layoutWindow()
        window?.isHidden = false
    }

    /// Full screen, or just the bar under the status bar when minimised, so
    /// the app underneath takes touches again.
    private func layoutWindow() {
        guard let window, let scene = window.windowScene else { return }
        let bounds = scene.screen.bounds
        if isMinimized {
            let top = scene.windows.first(where: { $0.isKeyWindow })?.safeAreaInsets.top ?? 44
            window.frame = CGRect(x: 0, y: 0, width: bounds.width, height: top + 48)
        } else {
            window.frame = bounds
        }
    }

    private func hide() {
        window?.isHidden = true
        window = nil
    }
    #else
    private func show() {
        if panel == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 560),
                                styleMask: [.titled, .closable, .fullSizeContentView],
                                backing: .buffered, defer: false)
            panel.title = "Call"
            panel.titlebarAppearsTransparent = true
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.contentView = NSHostingView(rootView: CallOverlayView())
            let delegate = PanelCloseDelegate()
            panel.delegate = delegate
            closeDelegate = delegate
            panel.center()
            self.panel = panel
        }
        NSApp.activate(ignoringOtherApps: true)
        panel?.makeKeyAndOrderFront(nil)
    }

    private func hide() {
        panel?.delegate = nil
        panel?.close()
        panel = nil
        closeDelegate = nil
    }

    /// The panel's close button hangs up (or declines a ringing call).
    private final class PanelCloseDelegate: NSObject, NSWindowDelegate {
        func windowShouldClose(_ sender: NSWindow) -> Bool {
            MainActor.assumeIsolated { CallService.shared.hangup() }
            return false
        }
    }
    #endif
}
