import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Where a tapped link opens, and the presenter for the in-app browser.
///
/// Every `OpenURLAction` that used to fall through to `.systemAction` asks
/// `route(_:)`: a `.fips` site always opens here over the mesh (never in
/// the system browser, which would send its npub to DNS); an http(s) page
/// opens here while "Open Links in Nostr Vault" is on (the default); any
/// other scheme goes to another app through `handOff(_:)`, which asks the
/// reader first unless it is mail, a call, a `nostr:` link or a web page.
///
/// The browser is presented over whatever is on top (a note or profile
/// sheet included): full screen on iPhone and iPad, its own window on the Mac.
@MainActor
enum InAppBrowser {
    /// Settings → Privacy → Open Links in Nostr Vault.
    static let openLinksKey = "browser.openLinksInApp"

    static var opensLinksInApp: Bool {
        UserDefaults.standard.object(forKey: openLinksKey) as? Bool ?? true
    }

    /// The answer for an `OpenURLAction`.
    static func route(_ url: URL) -> OpenURLAction.Result {
        // A group link (web page, app link or naddr): the group, not the page.
        if GroupLinkTap.open(url) { return .handled }
        // A post named in the text: its thread, here rather than in whichever
        // app answers to `nostr:`.
        if let code = PlainPostLinks.code(in: url) {
            PostSheet.show { NoteDetailViewWrapper(noteId: code, onDismiss: $0) }
            return .handled
        }
        switch FipsURL.route(url, inApp: opensLinksInApp) {
        case .mesh(let viewer): open(viewer)
        case .web(let page): open(page)
        // Shown as the browser's "can't open here" page, not handed on.
        case .refusedFips: open(url)
        case .system: handOff(url)
        }
        return .handled
    }

    // MARK: - Handing off to another app

    /// Opens `url` in another app. Web pages, `mailto:`, `tel:` and `nostr:`
    /// go straight through (`FipsURL.directHandoffSchemes`); anything else
    /// (`lightning:`, `bitcoin:`, a wallet or signer connect link, `intent:`,
    /// an unknown scheme) waits for the reader's yes, with the link shown,
    /// because a page or note can fake the tap. `before` runs only if it opens.
    static func handOff(_ url: URL, before: (() -> Void)? = nil) {
        let open = {
            before?()
            let scheme = url.scheme?.lowercased()
            if scheme == "http" || scheme == "https" { openInSystemBrowser(url) } else { PlatformURL.open(url) }
        }
        switch FipsURL.handoff(for: url) {
        case .direct: open()
        case .ask: confirmHandOff(url, open: open)
        // A FIPS Node or Meshign link from content: dropped (FipsURL.Handoff.refuse).
        case .refuse: return
        }
    }

    /// The link as the reader sees it in the question: whole, up to a length.
    nonisolated static func handOffText(_ url: URL) -> String {
        let text = url.absoluteString
        return text.count > 600 ? String(text.prefix(600)) + "…" : text
    }

    private static func confirmHandOff(_ url: URL, open: @escaping () -> Void) {
        let title = "Open in another app?"
        #if os(iOS)
        guard let top = topViewController() else { return }
        let alert = UIAlertController(title: title, message: handOffText(url), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Open", style: .default) { _ in open() })
        top.present(alert, animated: true)
        #else
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = handOffText(url)
        // Cancel first: Return keeps the reader where they are.
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Open")
        if let window = NSApp.keyWindow {
            alert.beginSheetModal(for: window) { if $0 == .alertSecondButtonReturn { open() } }
        } else if alert.runModal() == .alertSecondButtonReturn {
            open()
        }
        #endif
    }

    static func openInSystemBrowser(_ url: URL) {
        // Never a .fips address: there it would resolve the npub through DNS.
        // Nor one with no host here, which could turn out to be one.
        guard let host = url.host, !host.isEmpty, !FipsURL.isFipsHost(host), url.scheme?.lowercased() != FipsURL.scheme else { return }
        #if os(iOS)
        UIApplication.shared.open(url)
        #else
        NSWorkspace.shared.open(url)
        #endif
    }

    // MARK: - Presenting

    /// The Mesh browser (the profile picture's menu, Logen 2026-12-15): no
    /// page yet, the address bar empty and ready to type a `.fips` site in.
    static func openMeshBrowser() {
        open(nil)
    }

    #if os(iOS)
    /// `nil` opens the browser blank (`openMeshBrowser`).
    static func open(_ url: URL?) {
        // One page at a time: a minimized page closes before a new one opens.
        WebAudioSession.shared.close()
        present(InAppBrowserModel(url: url))
    }

    /// Shows the minimized page again, on the same model: no reload.
    static func reopenMinimized() {
        guard let model = WebAudioSession.shared.takeForReopen() else { return }
        present(model)
    }

    private static func present(_ model: InAppBrowserModel) {
        guard let top = topViewController() else { return }
        weak var host: UIViewController?
        let close = {
            model.close()
            host?.dismiss(animated: true)
        }
        model.onExternal = { link in
            // nostr: comes back into the app through its URL scheme; a
            // wallet or unknown link asks over the page, which stays on No.
            handOff(link, before: close)
        }
        // Minimize keeps a page that plays (WebAudioSession); one that
        // never played closes as Done does.
        let minimize: (() -> Void)? = WebAudioSession.minimizeEnabled ? {
            Task {
                await WebAudioSession.shared.minimize(model) { done in
                    if let host { host.dismiss(animated: true, completion: done) } else { done() }
                }
            }
        } : nil
        let controller = UIHostingController(rootView: InAppBrowserView(model: model, onClose: close, onMinimize: minimize))
        controller.modalPresentationStyle = .fullScreen
        controller.overrideUserInterfaceStyle = .dark
        host = controller
        top.present(controller, animated: true)
    }

    /// The app's own window, not the banner window that floats above it.
    static func appWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.windows.first { $0.isKeyWindow }
            ?? scene?.windows.first { $0.windowLevel == .normal && !$0.isHidden }
    }

    static func topViewController() -> UIViewController? {
        guard var top = appWindow()?.rootViewController else { return nil }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
    #else
    private static var windows: [NSWindow] = []
    /// A browser window is up (the Mac's mesh may run for its pages).
    static var isOpen: Bool { !windows.isEmpty }

    static func open(_ url: URL?) {
        let model = InAppBrowserModel(url: url)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 780),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = NSSize(width: 480, height: 400)
        window.title = "Nostr Vault Browser"
        window.tabbingMode = .preferred
        model.onExternal = { [weak window] link in
            handOff(link) { window?.close() }
        }
        window.contentView = NSHostingView(rootView: InAppBrowserView(model: model) { [weak window] in window?.close() }
            .padding(.top, 22))
        windows.append(window)
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated {
                model.close()
                windows.removeAll { $0 === window }
                if !isOpen { MacFipsMeshService.shared.browsingEnded() }
                if let token { NotificationCenter.default.removeObserver(token) }
            }
        }
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    #endif
}
