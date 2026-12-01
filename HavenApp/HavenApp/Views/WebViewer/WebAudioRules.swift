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
