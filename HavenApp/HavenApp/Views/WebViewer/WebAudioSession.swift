import Foundation
import WebKit
#if os(iOS)
import UIKit
#endif

/// Keeps one minimized browser page alive so its sound plays on (Audio plan
/// B9 PR 2, RESEARCH/NV_WEB_AUDIO_PILL_2026_11_26.md §2).
///
/// - Minimize asks the page (`WebMediaDriver`) whether it plays. A page that
///   never played anything closes, as Done does (Logen 2026-12-01: no silent
///   pill). A page that played stays, with its web view parked in the window
///   (a view outside any window is a hidden page to WebKit, which throttles it).
/// - Reopen shows the same model again: the page is never reloaded.
/// - Close (the pill's ✕) pauses the page, loads a blank page and lets the
///   model go, so nothing keeps playing or loading after it.
/// - One page at a time: opening any other link closes the minimized page
///   first, so a hidden mesh page never lives beside a new one.
///
/// iPhone and iPad only for now; the Mac waits (Logen 2026-12-01). The pill
/// itself, polling into the app-wide player and the lock screen, is PR 3.
@MainActor
final class WebAudioSession: ObservableObject {
    static let shared = WebAudioSession()

    /// Off until the pill (PR 3) can reopen a minimized page: without it a
    /// minimized page would play with no way back to it.
    static var minimizeEnabled = false

    /// The minimized page, if any.
    @Published private(set) var model: InAppBrowserModel?
    /// What the minimized page last reported (polled every half second).
    @Published private(set) var state: WebMediaDriver.State?

    private var pollTask: Task<Void, Never>?
    #if os(iOS)
    private var parking: UIView?
    #endif

    static let pollInterval: UInt64 = 500_000_000

    /// Asks the page what it plays.
    static func run(_ command: WebMediaDriver.Command, _ seconds: Double? = nil,
                    on webView: WKWebView) async -> WebMediaDriver.State? {
        let result = try? await webView.callAsyncJavaScript(
            WebMediaDriver.functionBody, arguments: WebMediaDriver.arguments(command, seconds),
            in: nil, contentWorld: .world(name: WebMediaDriver.contentWorldName))
        return (result as? String).flatMap(WebMediaDriver.State.decode)
    }

    /// Minimize: keeps `model` when its page has played, else closes it.
    /// `dismiss` takes the browser screen away; the page is parked after it.
    func minimize(_ model: InAppBrowserModel, dismiss: @escaping (@escaping () -> Void) -> Void) async {
        let state = await Self.run(.state, on: model.webView)
        // A player the driver can't reach (a cross-origin embed) still
        // counts when WebKit says the page is playing.
        let pagePlays = await model.webView.requestMediaPlaybackState() == .playing
        guard WebAudioRules.keepsOnMinimize(state, pagePlays: pagePlays) else {
            dismiss { Self.release(model) }
            return
        }
        if let old = self.model, old !== model { close() }
        self.model = model
        self.state = state
        dismiss { [weak self] in
            guard let self, self.model === model else { return }
            self.park(model.webView)
        }
        startPolling(model)
    }

    /// The browser screen shows the minimized page again; it is no longer
    /// minimized.
    func takeForReopen() -> InAppBrowserModel? {
        guard let model else { return nil }
        stopPolling()
        unpark()
        self.model = nil
        state = nil
        return model
    }

    /// The pill's ✕, and any new link (one page at a time).
    func close() {
        guard let model else { return }
        stopPolling()
        self.model = nil
        state = nil
        unpark()
        Self.release(model)
    }

    func play() { send(.play) }
    func pause() { send(.pause) }
    func skip(by seconds: Double) { send(.seekBy, seconds) }

    private func send(_ command: WebMediaDriver.Command, _ seconds: Double? = nil) {
        guard let model else { return }
        Task { [weak self] in
            let state = await Self.run(command, seconds, on: model.webView)
            guard let self, self.model === model else { return }
            if let state { self.state = state }
        }
    }

    /// Stops everything the page plays, frames the driver can't reach
    /// included, blanks it and lets it go.
    private static func release(_ model: InAppBrowserModel) {
        let webView = model.webView
        Task {
            _ = await run(.pause, on: webView)
            await webView.pauseAllMediaPlayback()
            webView.loadHTMLString("", baseURL: nil)
        }
        model.close()
        webView.removeFromSuperview()
    }

    private func startPolling(_ model: InAppBrowserModel) {
        stopPolling()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.pollInterval)
                guard !Task.isCancelled, let self, self.model === model else { return }
                let state = await Self.run(.state, on: model.webView)
                guard !Task.isCancelled, self.model === model else { return }
                self.state = state
            }
        }
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    // MARK: - Parking the web view

    /// A 1×1, nearly invisible, untouchable spot in the app's window, so
    /// WebKit still counts the page as in a window.
    private func park(_ webView: WKWebView) {
        #if os(iOS)
        guard let window = InAppBrowser.appWindow() else { return }
        let spot = parking ?? UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        spot.alpha = 0.01
        spot.isUserInteractionEnabled = false
        spot.clipsToBounds = true
        spot.accessibilityElementsHidden = true
        if spot.superview !== window { window.addSubview(spot) }
        webView.frame = spot.bounds
        spot.addSubview(webView)
        parking = spot
        #endif
    }

    private func unpark() {
        #if os(iOS)
        parking?.subviews.forEach { $0.removeFromSuperview() }
        parking?.removeFromSuperview()
        parking = nil
        #endif
    }
}
