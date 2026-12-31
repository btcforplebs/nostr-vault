import Foundation
import WebKit
#if os(iOS)
import UIKit
#endif

/// One in-app browser: its web view and what the chrome shows.
///
/// The web view has its own non-persistent data store (nothing it stores
/// outlives it, and it shares nothing with the app), no script message
/// handlers (no bridge into the app), the `.fips` block rules, and the
/// `nvfips://` handler for mesh pages.
@MainActor
final class InAppBrowserModel: ObservableObject {
    enum Kind: Equatable {
        /// Read over the FIPS mesh with the mesh key: the site never sees this device's IP.
        case mesh
        /// The internet: the site sees this device's IP, as in any browser.
        case web
    }

    @Published private(set) var address = ""
    @Published private(set) var title = ""
    @Published private(set) var kind: Kind = .web
    @Published private(set) var isLoading = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    /// "Waiting for the mesh…" while a mesh page waits for its tree parent.
    @Published private(set) var meshStatus: String?
    /// A web page that failed to load, in plain words.
    @Published private(set) var failure: String?
    /// An internet page the reader tapped from a mesh page, waiting on their yes.
    @Published var leavingMesh: URL?
    /// Another mesh site the reader tapped from a page, waiting on their yes.
    @Published var openingMesh: URL?
    /// One of My Devices on another port, tapped from a page: only a typed address opens it.
    @Published var mustType: URL?
    /// Another FIPS Node key answered: "Trust it?" is up.
    @Published var otherNode = false
    /// False until the `.fips` block rules are in: no page loads before.
    @Published private(set) var ready = false

    /// Made again after a background drop (iOS, `dropForBackground`).
    @Published private(set) var webView: WKWebView
    /// Links the browser does not open (`nostr:`, `mailto:`…), handed back to the app.
    var onExternal: ((URL) -> Void)?

    private let handler: FipsSchemeHandler
    private let navigation: InAppBrowserNavigation
    private var observers: [NSKeyValueObservation] = []
    private var pending: URL?
    /// The site the reader last typed (`MeshPageRules.needsTyping`).
    private var typedSite: URL?
    /// The saved site the reader last tapped in their list: that exact address counts as typed.
    private var savedPage: URL?
    private var recovery = BrowserCrashRecovery()
    /// The `.fips` block rules once compiled, for a web view made again.
    private var rules: WKContentRuleList?
    #if os(iOS)
    /// The page dropped on background, opened again on return.
    private var dropped: URL?
    private var closed = false
    private var appObservers: [NSObjectProtocol] = []
    #endif

    /// Opened with no page (the Mesh browser): the bar starts focused.
    let startsBlank: Bool

    /// `nil` starts blank, as a mesh page, with an empty address bar.
    init(url: URL?, ingress: @escaping FipsSchemeHandler.Ingress = FipsSchemeHandler.live) {
        let handler = FipsSchemeHandler(ingress: ingress, route: FipsSchemeHandler.liveRoute)
        let navigation = InAppBrowserNavigation()
        self.handler = handler
        self.navigation = navigation
        startsBlank = url == nil
        webView = Self.makeWebView(handler: handler, navigation: navigation)

        handler.onStatus = { [weak self] status in self?.meshStatus = status }
        handler.onOtherNode = { [weak self] in self?.otherNode = true }
        navigation.onExternal = { [weak self] url in self?.onExternal?(url) }
        navigation.onLeaveMesh = { [weak self] url in self?.leavingMesh = url }
        navigation.onOpenMesh = { [weak self] url in self?.openingMesh = url }
        navigation.onMustType = { [weak self] url in self?.mustType = url }
        navigation.ownDevices = FipsSchemeHandler.ownDevices
        navigation.onFailure = { [weak self] error in
            self?.failure = (error as NSError).localizedDescription
        }
        navigation.onProcessGone = { [weak self] in self?.processGone() }
        observe()
        #if os(iOS)
        observeApp()
        #endif
        pending = url
        if url == nil { kind = .mesh }
        Task { await installRules() }
    }

    /// One web view: its own non-persistent store, the `nvfips://` handler,
    /// the link scripts and the navigation rules. The `.fips` block rules
    /// are added after (`installRules`), before any page loads.
    private static func makeWebView(handler: FipsSchemeHandler, navigation: InAppBrowserNavigation) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        InAppBrowserNavigation.keepFipsNamesOffDNS(in: config.websiteDataStore)
        config.setURLSchemeHandler(handler, forURLScheme: FipsURL.scheme)
        config.userContentController.addUserScript(WKUserScript(
            source: InAppBrowserNavigation.rewriteScript, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
        config.userContentController.addUserScript(WKUserScript(
            source: InAppBrowserNavigation.meshGuardScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        #if os(iOS)
        config.allowsInlineMediaPlayback = true
        #endif
        config.applicationNameForUserAgent = safariApplicationName
        let webView = BrowserPageView(frame: .zero, configuration: config)
        webView.navigationDelegate = navigation
        webView.uiDelegate = navigation
        webView.allowsBackForwardNavigationGestures = true
        // Dark behind a page that is still loading, not a white flash.
        #if os(iOS)
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        #else
        webView.underPageBackgroundColor = .black
        #endif
        return webView
    }

    /// The page sees Safari's own user agent tail. A bare web view leaves
    /// "Version/… Safari/…" off, and some sites (YouTube live chat) then
    /// refuse to load parts of the page as an unsupported browser.
    /// Safari's version follows the OS major version.
    private static var safariApplicationName: String {
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .phone {
            return "Version/\(major).0 Mobile/15E148 Safari/604.1"
        }
        #endif
        return "Version/\(major).0 Safari/605.1.15"
    }

    private func installRules() async {
        guard let rules = await InAppBrowserNavigation.compileBlockRules() else {
            // Without the rules a page's .fips images would go to DNS: no page at all.
            failure = "The browser couldn't start safely."
            return
        }
        self.rules = rules
        webView.configuration.userContentController.add(rules)
        ready = true
        if let pending {
            self.pending = nil
            open(pending)
        }
    }

    private func observe() {
        observers = [
            webView.observe(\.url, options: [.initial, .new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.urlChanged(view.url) }
            },
            webView.observe(\.title, options: [.new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.title = view.title ?? "" }
            },
            webView.observe(\.isLoading, options: [.new]) { [weak self] view, _ in
                MainActor.assumeIsolated {
                    self?.isLoading = view.isLoading
                    if view.isLoading { self?.failure = nil }
                }
            },
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.progress = view.estimatedProgress }
            },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.canGoBack = view.canGoBack }
            },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.canGoForward = view.canGoForward }
            },
        ]
    }

    private func urlChanged(_ url: URL?) {
        guard let url, url.scheme != "about" else { return }
        if let site = FipsURL.siteURL(forViewer: url) {
            kind = .mesh
            address = site.absoluteString
        } else {
            kind = .web
            address = url.absoluteString
        }
    }

    /// The page's process died and the view went blank: reload once, and if it dies again right away say so with
    /// Try Again (BrowserCrashRecovery) instead of a blank page.
    private func processGone() {
        let url = webView.url ?? URL(string: address)
        switch recovery.processDied(at: Date()) {
        case .reload where url.map(Self.mayRepeat) == true:
            failure = nil
            if webView.url != nil { webView.reload() } else if let url { load(url) }
        default:
            isLoading = false
            failure = BrowserCrashRecovery.message
        }
    }

    /// Whether the page may load again with nobody asking (`MeshPageRules.mayRepeat`).
    private static func mayRepeat(_ url: URL) -> Bool {
        guard case .mesh(let viewer) = FipsURL.route(url, inApp: true) else { return true }
        return MeshPageRules.mayRepeat(viewer)
    }

    // MARK: - Actions

    /// Opens `url` here: a `.fips` site over the mesh, an http(s) page on the web.
    func open(_ url: URL) {
        guard ready else {
            pending = url
            return
        }
        recovery.readerActed()
        load(url)
    }

    private func load(_ url: URL) {
        failure = nil
        switch FipsURL.route(url, inApp: true) {
        case .mesh(let viewer):
            kind = .mesh
            address = FipsURL.siteURL(forViewer: viewer)?.absoluteString ?? address
            guard MeshPageRules.mayLoad(viewer, typedSite: typedSite, savedPage: savedPage,
                                        ownDevices: FipsSchemeHandler.ownDevices()) else {
                webView.loadHTMLString(FipsSchemeHandler.page(.typeAddress, url: viewer), baseURL: nil)
                return
            }
            navigation.openMesh(viewer, in: webView)
        case .web(let page):
            kind = .web
            address = page.absoluteString
            // The reader asked for it: allowed even from a mesh page.
            navigation.allowedOnce = page
            webView.load(URLRequest(url: page))
        case .refusedFips:
            kind = .mesh
            address = url.absoluteString
            webView.loadHTMLString(FipsSchemeHandler.page(.refused, url: url), baseURL: nil)
        case .system:
            onExternal?(url)
        }
    }

    /// The address bar's Go. Returns false for text that is not an address.
    @discardableResult
    func submit(_ text: String) -> Bool {
        guard let url = FipsURL.typedURL(text) else { return false }
        if case .mesh(let viewer) = FipsURL.route(url, inApp: true) { typedSite = viewer }
        open(url)
        return true
    }

    /// A tap in the reader's own list of saved sites. Only the app's list calls this, never a page.
    func openSaved(_ site: SavedSite) {
        guard let url = site.url else { return }
        if case .mesh(let viewer) = FipsURL.route(url, inApp: true) { savedPage = viewer }
        open(url)
    }

    /// The page on screen as a saved site's address. Nil while another page
    /// is on its way, since the web view already names that one, and for
    /// anything that can't be saved.
    var addressToSave: String? {
        guard failure == nil, !(webView.isLoading && navigation.loading != nil) else { return nil }
        return webView.url.flatMap(SavedSite.address(for:))
    }

    /// Nothing opened yet: the saved sites show instead of a page.
    var hasNoPage: Bool { address.isEmpty && pending == nil && failure == nil }

    /// The reader said yes to leaving the mesh for `leavingMesh`.
    func leaveMesh() {
        guard let url = leavingMesh else { return }
        leavingMesh = nil
        open(url)
    }

    /// The reader said yes to opening `openingMesh`.
    func openMesh() {
        guard let url = openingMesh else { return }
        openingMesh = nil
        open(url)
    }

    /// The reader said yes to the FIPS Node that answers now.
    func trustNode() {
        Task {
            await FipsSchemeHandler.trustNewNode()
            webView.reload()
        }
    }

    func reloadOrStop() {
        if isLoading { webView.stopLoading() } else if failure != nil, let url = webView.url ?? URL(string: address) {
            open(url)
        } else {
            webView.reload()
        }
    }

    func goBack() {
        navigation.goBack(in: webView)
    }

    func goForward() {
        navigation.goForward(in: webView)
    }

    /// What Share hands out: a mesh page as its `http://<npub>.fips/…` address.
    var shareURL: URL? {
        guard let url = webView.url else { return URL(string: address) }
        return FipsURL.siteURL(forViewer: url) ?? (url.scheme == "about" ? nil : url)
    }

    /// The page for Safari / the default browser: web pages only. A mesh
    /// page there would resolve its npub through DNS.
    var systemBrowserURL: URL? {
        guard kind == .web, let url = shareURL, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    /// The browser is closing: stop loads so nothing keeps reading after it.
    func close() {
        webView.stopLoading()
        observers.removeAll()
        #if os(iOS)
        closed = true
        dropped = nil
        appObservers.forEach(NotificationCenter.default.removeObserver)
        appObservers.removeAll()
        #endif
    }

    #if os(iOS)
    // MARK: - Background (LogePhone freeze, 2026-12-05)

    /// A page left open behind the app kept its web content process: 697 MB
    /// beside the app's 1.2 GB on LogePhone on 12-05, and 1.86 GB at that
    /// day's 13:03Z jetsam, which pushed the whole phone out of memory. In
    /// the background the web view is let go (its process with it) and the
    /// page opens again, fresh, on return. A minimized page that plays
    /// (WebAudioSession) stays: its sound is the point.
    private func observeApp() {
        let center = NotificationCenter.default
        appObservers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.dropForBackground() }
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reopenAfterBackground() }
            },
        ]
    }

    func dropForBackground() {
        guard !closed, dropped == nil, WebAudioSession.shared.model !== self else { return }
        guard let url = webView.url ?? pending ?? URL(string: address), url.scheme != "about" else { return }
        dropped = url
        pending = nil
        let old = webView
        old.stopLoading()
        observers.removeAll()
        old.navigationDelegate = nil
        old.uiDelegate = nil
        // A fresh view in its place (no page, no process until it loads);
        // the old one goes when the browser screen lets it go.
        webView = Self.makeWebView(handler: handler, navigation: navigation)
        if let rules { webView.configuration.userContentController.add(rules) }
        observe()
        isLoading = false
        progress = 0
    }

    func reopenAfterBackground() {
        guard !closed, let url = dropped else { return }
        dropped = nil
        guard Self.mayRepeat(url) else {
            failure = "This page closed while Nostr Vault was in the background. Tap Try Again to load it again."
            return
        }
        if ready { load(url) } else { pending = url }
    }
    #endif
}
