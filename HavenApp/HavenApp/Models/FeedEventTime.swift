import Foundation

/// The range of `created_at` values a feed accepts from a relay.
///
/// Anyone can sign an event with any timestamp. A value near `Int64.max`
/// traps in `Int(Double)` and a value near `Int64.min` overflows the `- 1`
/// of a page cursor, so a single hostile event could crash a feed on every
/// open (RESEARCH NV_CRASH_FEEDTAB_SOURCES 2026-12-16). Parsers drop events
/// outside 0 ... now + 10 min, and cursors step back with saturating math.
enum FeedEventTime {
    /// How far in the future an event may be dated (relay clock drift).
    static let futureSlack: Int64 = 600

    static func nowSeconds(_ now: Date = Date()) -> Int64 {
        Int64(now.timeIntervalSince1970)
    }

    /// Whether a relay-sent `created_at` is usable.
    static func isSane(_ createdAt: Int64, now: Int64 = nowSeconds()) -> Bool {
        createdAt >= 0 && createdAt <= now + futureSlack
    }

    /// Whether a parsed date is usable. Non-finite dates are not.
    static func isSane(_ date: Date, now: Int64 = nowSeconds()) -> Bool {
        let seconds = date.timeIntervalSince1970
        guard seconds.isFinite else { return false }
        return seconds >= 0 && seconds <= Double(now + futureSlack)
    }

    /// Whole seconds of a date, clamped into the sane range (never traps).
    static func seconds(_ date: Date, now: Int64 = nowSeconds()) -> Int64 {
        let raw = date.timeIntervalSince1970
        guard raw.isFinite, raw > 0 else { return 0 }
        let cap = now + futureSlack
        return raw >= Double(cap) ? cap : Int64(raw)
    }

    /// The `until` for the page before `seconds`: one second earlier, never
    /// below 0.
    static func before(_ seconds: Int64) -> Int64 {
        seconds > 0 ? seconds - 1 : 0
    }
}
