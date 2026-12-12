import Foundation

/// The media engine's small pure rules (NV 3.5, E3): which stored size a
/// picture is kept at, when a failed download tries again, and which links
/// the engine fetches itself. Tested in MediaLogicTests; the engine is
/// `Services/MediaEngine/`.
enum MediaEngineRules {
    /// Longest side, in pixels, of the copies the pixel store keeps. A view
    /// asks for its own size times the screen scale and gets the smallest
    /// bucket that covers it: a 120 pt tile at 3x is 480, a 390 pt feed photo
    /// is 1280 (about 5 MB decoded). In pixels, not points, so a 3x screen
    /// doesn't keep copies 9x as big as meant (Tron #3598 review).
    static let buckets: [Int] = [240, 480, 960, 1280, 2048]

    /// The bucket for a view `points` long on its longest side on a `scale`x
    /// screen (0 or less = the biggest).
    static func bucket(forPoints points: Double, scale: Double) -> Int {
        let pixels = points * max(scale, 1)
        guard pixels > 0 else { return buckets.last! }
        return buckets.first { Double($0) >= pixels } ?? buckets.last!
    }

    /// Buckets that can serve a `bucket` ask: itself, then bigger ones
    /// (shrunk on read).
    static func servingBuckets(for bucket: Int) -> [Int] {
        buckets.filter { $0 >= bucket }
    }

    /// Waits before each retry of a failed download: 2 s, 8 s, 30 s, then
    /// "Try again" waits for a tap.
    static let retryDelays: [TimeInterval] = [2, 8, 30]

    static func retryDelay(afterFailures failures: Int) -> TimeInterval? {
        guard failures >= 1, failures <= retryDelays.count else { return nil }
        return retryDelays[failures - 1]
    }

    /// Whether a failure may pass with time: a dropped or timed-out link, or
    /// a 5xx / 408 / 429. A 4xx (gone, refused) and a file over the cap don't.
    static func isTransient(status: Int?, urlErrorCode: Int?) -> Bool {
        if let status { return status >= 500 || status == 408 || status == 429 }
        guard let code = urlErrorCode else { return false }
        let transient: Set<Int> = [
            NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost, NSURLErrorNotConnectedToInternet,
            NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed, NSURLErrorCannotFindHost,
            NSURLErrorInternationalRoamingOff, NSURLErrorDataNotAllowed, NSURLErrorSecureConnectionFailed,
        ]
        return transient.contains(code)
    }

    /// The links the engine fetches itself: plain web links. A local, mesh,
    /// `blossom:`, `htree://` or file link keeps its own loader.
    static func fetchesItself(_ url: URL, isLocal: Bool, isMeshOnly: Bool) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return false }
        return !isLocal && !isMeshOnly
    }

    /// The store key for a picture: its sha256 when the note gave one (the
    /// same file on two hosts is kept once), else its link.
    static func storeKey(url: URL, sha256: String?) -> String {
        if let sha256, sha256.count == 64 { return "x-" + sha256.lowercased() }
        return "u-" + url.absoluteString
    }
}
