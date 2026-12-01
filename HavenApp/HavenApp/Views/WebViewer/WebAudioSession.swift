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
/// The page becomes the app-wide player's one item (`MusicPlayerService.playWeb`),
/// so the mini player, the lock screen and the one-at-a-time rule come from
/// there; tapping the mini player reopens the page. iPhone and iPad only for
/// now; the Mac waits (Logen 2026-12-01).
@MainActor
final class WebAudioSession: ObservableObject {
    static let shared = WebAudioSession()

    /// Off until the device spike (NV_WEB_AUDIO_PILL §6) passes on the
    /// iPhone 12 mini: background play, Now Playing ownership and resume
    /// without a gesture are not proven on a device yet.
    static var minimizeEnabled = false

    /// The minimized page, if any.
    @Published private(set) var model: InAppBrowserModel?
    /// What the minimized page last reported (polled every half second).
    @Published private(set) var state: WebMediaDriver.State?

    private var pollTask: Task<Void, Never>?
    /// Counts commands sent to the page. A poll that set out before the
    /// latest command answers with the page as it was, and would flip the
    /// pill's button back for a moment (seen in the sim spike), so its
    /// answer is dropped.
    private var commandCount = 0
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
        MusicPlayerService.shared.playWeb(state, pageTitle: model.title, host: Self.host(of: model))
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
        MusicPlayerService.shared.detachWebSource()
        unpark()
        self.model = nil
        state = nil
        return model
    }

    /// The pill's ✕, and any new link (one page at a time).
    func close() {
        guard let model else { return }
        stopPolling()
        MusicPlayerService.shared.detachWebSource()
        self.model = nil
        state = nil
        unpark()
        Self.release(model)
    }

    func play() { send(.play) }
    func pause() { send(.pause) }
    func skip(by seconds: Double) { send(.seekBy, seconds) }
    func seek(to seconds: Double) { send(.seekTo, seconds) }

    /// The site's host, the pill's stand-in for an artist.
    static func host(of model: InAppBrowserModel) -> String {
        URL(string: model.address)?.host ?? ""
    }

    private func send(_ command: WebMediaDriver.Command, _ seconds: Double? = nil) {
        guard let model else { return }
        commandCount += 1
        Task { [weak self] in
            let state = await Self.run(command, seconds, on: model.webView)
            guard let self, self.model === model else { return }
            if let state { self.publish(state, from: model) }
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
                let sentAfter = self.commandCount
                let state = await Self.run(.state, on: model.webView)
                guard !Task.isCancelled, self.model === model else { return }
                if self.commandCount == sentAfter { self.publish(state, from: model) }
            }
        }
    }

    /// A page answer reaches the player (pill, lock screen).
    private func publish(_ state: WebMediaDriver.State?, from model: InAppBrowserModel) {
        guard let state else { return }
        self.state = state
        MusicPlayerService.shared.webStateChanged(state, pageTitle: model.title, host: Self.host(of: model))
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

extension WebAudioRules {
    /// The player's item for a minimized page.
    static func track(_ state: WebMediaDriver.State?, pageTitle: String, host: String) -> PlayerTrack {
        let info = info(state, pageTitle: pageTitle, host: host)
        return PlayerTrack(id: "web:page", title: info.title, artist: info.artist, artworkURL: info.artworkURL,
                           audioURL: nil, duration: info.duration, isLive: info.isLive, source: .web)
    }
}
