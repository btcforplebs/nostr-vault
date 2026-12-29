import Foundation

/// Where an item in the app's one player comes from (Audio plan B2). Live
/// streams and minimized clips keep their own flags (`isLive`, `isVideo`)
/// and have no source.
enum AudioSource: Hashable {
    /// A song from Wavlake's catalog (today's Music tab).
    case wavlake
    /// A Nostr music event, by its address `kind:pubkey:d` (B3).
    case nostrTrack(address: String)
    /// A podcast episode, by its feed's item guid (B4 / B6).
    case episode(guid: String)
    /// Sound from a page in the in-app browser (A8 / B9).
    case web

    /// Talk and web pages skip by seconds instead of song to song, and can
    /// play faster, the way podcast apps do.
    var skipsBySeconds: Bool {
        switch self {
        case .episode, .web: return true
        case .wavlake, .nostrTrack: return false
        }
    }

    /// Speed is for episodes. A web page keeps its own speed control: the
    /// page driver only plays, pauses and seeks (Audio plan B9).
    var allowsSpeed: Bool {
        if case .episode = self { return true }
        return false
    }

    /// An episode picks up where you left it. A web page keeps its own
    /// place, and songs start over.
    var remembersPosition: Bool {
        if case .episode = self { return true }
        return false
    }
}

/// Speed and skip for episodes and web pages.
enum AudioPlaybackRules {
    /// Speeds the speed button steps through, in order.
    static let speeds: [Float] = [1, 1.25, 1.5, 1.75, 2]
    /// Back 15 s, forward 30 s: the usual podcast-app pair.
    static let skipBackSeconds: Double = 15
    static let skipForwardSeconds: Double = 30

    /// Repeat is for songs. An episode or a web page has no repeat button, so
    /// one left on from music must not loop it.
    static func repeats(_ source: AudioSource?) -> Bool { source?.skipsBySeconds != true }

    /// The next speed after `rate`, back to 1× after 2×. A speed off the
    /// list goes to the next one above it.
    static func nextSpeed(after rate: Float) -> Float {
        speeds.first { $0 > rate + 0.001 } ?? speeds[0]
    }

    /// A rate the player may use: on the list, otherwise 1×.
    static func clampedSpeed(_ rate: Float) -> Float {
        speeds.contains(rate) ? rate : 1
    }
}

/// Where each episode was left, so it picks up there next time. Kept small:
/// a place under 15 s, or within 30 s of the end (finished), is dropped, and
/// only the newest 300 are kept.
struct AudioResumePositions: Codable, Equatable {
    struct Entry: Codable, Equatable {
        var seconds: Double
        var savedAt: Date
    }

    static let minimumSeconds: Double = 15
    static let finishedMarginSeconds: Double = 30
    static let limit = 300

    private(set) var entries: [String: Entry] = [:]

    func position(for id: String) -> Double? { entries[id]?.seconds }

    /// Records `seconds` into item `id` of length `duration` (0 or nil when
    /// not known yet). Returns whether anything changed.
    @discardableResult
    mutating func record(id: String, seconds: Double, duration: Double?, now: Date = Date()) -> Bool {
        let finished: Bool = {
            guard let duration, duration.isFinite, duration > 0 else { return false }
            return seconds >= duration - Self.finishedMarginSeconds
        }()
        guard seconds.isFinite, seconds >= Self.minimumSeconds, !finished else {
            return entries.removeValue(forKey: id) != nil
        }
        entries[id] = Entry(seconds: seconds, savedAt: now)
        if entries.count > Self.limit {
            let oldest = entries.sorted { $0.value.savedAt < $1.value.savedAt }.prefix(entries.count - Self.limit)
            for (key, _) in oldest { entries.removeValue(forKey: key) }
        }
        return true
    }

    /// Played to the end: next time starts over.
    @discardableResult
    mutating func finish(id: String) -> Bool { entries.removeValue(forKey: id) != nil }
}
