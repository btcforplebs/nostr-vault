import Foundation

/// When a page in the browser may open a `.fips` site, and when the app may
/// ask one again (Tron's R2, 2026-12-22). A request to a mesh site carries
/// this device's mesh key, which the owner's own devices trust, so a page
/// must never send one by itself.
enum MeshPageRules {
    /// What to do with a page's move to a mesh site.
    enum Verdict: Equatable {
        case open
        /// Ask the reader first, natively.
        case ask
        /// One of the owner's own devices on another port: only a typed address opens it.
        case mustType
        case drop
    }

    /// `from` is the site on screen, nil for a web page or none. The same
    /// npub and port moves freely. Anything else needs a link (or the way
    /// back) and a real touch, which a page's `a.click()` doesn't have, and
    /// then the reader's yes.
    static func verdict(to viewer: URL, from: URL?, byLink: Bool, touched: Bool, ownDevices: Set<String>) -> Verdict {
        if let from, FipsURL.sameSite(from, viewer) { return .open }
        guard byLink, touched else { return .drop }
        return needsTyping(viewer, ownDevices: ownDevices) ? .mustType : .ask
    }

    /// A port other than 80 on one of My Devices.
    static func needsTyping(_ viewer: URL, ownDevices: Set<String>) -> Bool {
        guard let npub = FipsURL.npub(inViewer: viewer) else { return false }
        return FipsURL.port(inViewer: viewer) != FipsURL.meshPort && ownDevices.contains(npub)
    }

    /// Whether the app may load `viewer` for the reader. A port other than 80
    /// on one of My Devices needs a typed address, which covers that whole
    /// site, or a tap in Saved sites, which covers the saved address only.
    static func mayLoad(_ viewer: URL, typedSite: URL?, savedPage: URL?, ownDevices: Set<String>) -> Bool {
        guard needsTyping(viewer, ownDevices: ownDevices) else { return true }
        return typedSite.map { FipsURL.sameSite($0, viewer) } == true || savedPage == viewer
    }

    /// How long after a touch a link still counts as tapped.
    static let touchWindow: TimeInterval = 3

    static func isTouch(at touch: TimeInterval?, now: TimeInterval) -> Bool {
        guard let touch else { return false }
        return now >= touch && now - touch <= touchWindow
    }

    /// Whether the app may send a page's request again with nobody asking.
    /// On port 80 a site is a page to read. On any other port a GET may do
    /// something, so once sent it is never repeated.
    static func mayRepeat(_ viewer: URL) -> Bool {
        FipsURL.npub(inViewer: viewer) == nil || FipsURL.port(inViewer: viewer) == FipsURL.meshPort
    }

    /// `sent`: an earlier ask may have reached the site (`MeshOnceDoor.sent`).
    static func mayAskAgain(_ viewer: URL, sent: Bool) -> Bool {
        mayRepeat(viewer) || !sent
    }
}
