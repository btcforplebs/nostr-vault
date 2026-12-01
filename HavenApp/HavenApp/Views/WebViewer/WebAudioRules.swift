import Foundation

/// The minimize rule, as a pure function (MediaLogicTests).
enum WebAudioRules {
    /// A page that has played (or plays) stays as a pill; one that never
    /// played anything, or can't be read, closes.
    /// - Parameter pagePlays: WebKit's own word that something on the page
    ///   plays, for embeds the driver can't reach.
    static func keepsOnMinimize(_ state: WebMediaDriver.State?, pagePlays: Bool = false) -> Bool {
        if pagePlays { return true }
        guard let state else { return false }
        return state.found && (state.playing || state.hasPlayed)
    }
}

/// What the pill and the lock screen show for a minimized page.
struct WebPillInfo: Equatable {
    var title: String
    var artist: String
    var artworkURL: URL?
    /// Seconds; nil when unknown or live.
    var duration: Int?
    var isLive: Bool
}

extension WebAudioRules {
    /// The page's Media Session first, then its title; the site's host
    /// stands in for an artist. Only an http(s) artwork link is used.
    static func info(_ state: WebMediaDriver.State?, pageTitle: String, host: String) -> WebPillInfo {
        let trimmed = { (s: String?) in (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let title = [trimmed(state?.title), trimmed(pageTitle), trimmed(host)].first { !$0.isEmpty } ?? "Web page"
        let artist = [trimmed(state?.artist), trimmed(host)].first { !$0.isEmpty } ?? ""
        let art = state?.artwork.flatMap(URL.init(string:)).flatMap { url in
            ["https", "http"].contains(url.scheme?.lowercased() ?? "") ? url : nil
        }
        let duration = state?.duration.flatMap { $0.isFinite && $0 > 0 ? Int($0.rounded()) : nil }
        return WebPillInfo(title: title, artist: artist == title ? "" : artist, artworkURL: art,
                           duration: duration, isLive: state?.live == true)
    }
}
