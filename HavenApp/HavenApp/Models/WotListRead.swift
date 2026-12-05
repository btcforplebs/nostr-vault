import Foundation

/// What a list rebuild does about the web of trust (V-A9). The Vault list
/// and the Live Vault column rebuild on every arriving event; with no web
/// loaded yet, each rebuild read `wot_cache.json` (and its links file, a few
/// MB) on the main thread. A rebuild now uses the web held in memory and,
/// when the file has a web not loaded yet, starts one read off the main
/// thread; the lists rebuild again when it lands (`$wotPubkeys`).
enum WotListRead {
    enum Step: Equatable {
        /// Judge by the web in memory (follows only while none is loaded).
        case useHeld
        /// Same, and start the file read off the main thread.
        case readOffMain
    }

    static func step(graphEmpty: Bool, needsRead: Bool, readInFlight: Bool) -> Step {
        graphEmpty && needsRead && !readInFlight ? .readOffMain : .useHeld
    }
}
