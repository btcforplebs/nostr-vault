import Foundation

/// Streaming sats while listening (F4 design §4c-§4d). Pure, so tests and
/// the Android twin (`service/audio/ValueStreamLedger.kt`) pin the rules:
/// - accrue `rate × content-minutes` on the media clock (2× speed pays per
///   minute of episode; pauses and skipped parts don't count);
/// - split by the episode's recipients, fee recipients off the top,
///   keysend-only (`node`) recipients skipped and not moved to others;
/// - settle a recipient in batches: once it is owed max(min, 50 sats), or
///   on a flush (episode end, 10 min paused, background) once it is owed
///   its minimum; refuse a settle whose fee reserve is over 10%;
/// - hard caps per episode and per day, fees included;
/// - leftovers under a minimum stay owed 30 days, then are dropped.
struct ValueStreamLedger: Codable, Equatable {
    struct Settings: Codable, Equatable {
        var enabled = false
        var satsPerMinute: Int = 10
        var capPerEpisode: Int = 500
        var capPerDay: Int = 2_000
    }

    /// One payee: a lightning address and its share.
    struct Recipient: Codable, Equatable, Hashable {
        var name: String?
        var address: String
        var split: Int
        var isFee = false
        /// "lnaddress" pays; "node" (keysend) can't be paid from a melt.
        var type = "lnaddress"
        /// The recipient's Nostr key, when known (a verified host, a song's
        /// author): a boost zaps it when its LNURL takes zaps (§4e).
        var pubkey: String? = nil

        var payable: Bool { type == "lnaddress" && address.contains("@") }
    }

    struct Owed: Codable, Equatable {
        var msat: Int64 = 0
        var since: Int64
        /// A settle went to the mint and hasn't come back (wallet §4 risk 3).
        var inFlightMsat: Int64 = 0
    }

    static let floorSats: Int64 = 50
    static let maxFeeShare = 0.10
    static let leftoverDays: Int64 = 30

    var owed: [String: Owed] = [:]
    /// Paid, fees included, per episode id and per UTC day ("2026-12-05").
    var paidPerEpisode: [String: Int64] = [:]
    var paidPerDay: [String: Int64] = [:]
    /// Sub-msat remainder of the clock, so short ticks add up.
    var carryMsat: Double = 0

    // MARK: - Clock

    /// Content seconds a tick may count: the media position moved forward
    /// by about what the wall clock and rate allow. A seek (a jump) counts
    /// nothing; a pause counts nothing.
    static func contentSeconds(from old: Double, to new: Double, wall: Double, rate: Double, playing: Bool) -> Double {
        guard playing, wall > 0, new > old else { return 0 }
        let moved = new - old
        let expected = wall * max(rate, 0.1)
        return moved <= expected * 1.5 + 1 ? moved : 0
    }

    // MARK: - Splits

    /// Each payable recipient's share of `msat`: fee recipients take their
    /// percent off the top, the rest is split by `split`. Unpayable shares
    /// are dropped, not moved (call 3).
    static func shares(_ msat: Double, recipients: [Recipient]) -> [String: Double] {
        var out: [String: Double] = [:]
        var rest = msat
        for r in recipients where r.isFee {
            let cut = msat * Double(min(max(r.split, 0), 100)) / 100
            rest -= cut
            if r.payable { out[r.address, default: 0] += cut }
        }
        let normal = recipients.filter { !$0.isFee }
        let total = normal.reduce(0) { $0 + max($1.split, 0) }
        guard total > 0, rest > 0 else { return out }
        for r in normal where r.payable {
            out[r.address, default: 0] += rest * Double(max(r.split, 0)) / Double(total)
        }
        return out
    }

    // MARK: - Accrue

    /// Adds `seconds` of content at the settings' rate, if streaming is on
    /// and neither cap is reached. Returns false when a cap stopped it.
    @discardableResult
    mutating func accrue(seconds: Double, settings: Settings, recipients: [Recipient],
                         episode: String, day: String, now: Int64) -> Bool {
        guard settings.enabled, seconds > 0 else { return true }
        guard !capped(settings: settings, episode: episode, day: day) else { return false }
        let msat = Double(settings.satsPerMinute) * 1000 * seconds / 60 + carryMsat
        let parts = Self.shares(msat, recipients: recipients)
        var used = 0.0
        for (address, m) in parts {
            let whole = Int64(m)
            guard whole > 0 else { continue }
            owed[address, default: Owed(since: now)].msat += whole
            used += Double(whole)
        }
        carryMsat = parts.isEmpty ? 0 : max(0, msat - used)
        return true
    }

    func capped(settings: Settings, episode: String, day: String) -> Bool {
        (paidPerEpisode[episode] ?? 0) + owedTotal / 1000 >= Int64(settings.capPerEpisode)
            || (paidPerDay[day] ?? 0) + owedTotal / 1000 >= Int64(settings.capPerDay)
    }

    var owedTotal: Int64 { owed.values.reduce(0) { $0 + $1.msat + $1.inFlightMsat } }

    // MARK: - Settle

    /// Recipients to pay now, with the msat to send (whole sats). `minSat`
    /// is each address's LNURL `minSendable` in sats, when known.
    func due(flush: Bool, minSat: [String: Int64]) -> [(address: String, msat: Int64)] {
        owed.compactMap { address, o in
            guard o.inFlightMsat == 0 else { return nil }
            let sats = o.msat / 1000
            let min = max(minSat[address] ?? 1, 1)
            let threshold = flush ? min : max(min, Self.floorSats)
            return sats >= threshold ? (address, sats * 1000) : nil
        }.sorted { $0.address < $1.address }
    }

    /// True when the mint's fee reserve is too big a share of a settle.
    static func feeTooHigh(amountSat: Int64, feeReserveSat: Int64) -> Bool {
        Double(feeReserveSat) > Double(amountSat) * maxFeeShare
    }

    mutating func markInFlight(_ address: String, msat: Int64) {
        guard var o = owed[address], o.msat >= msat else { return }
        o.msat -= msat
        o.inFlightMsat += msat
        owed[address] = o
    }

    /// The settle came back paid: count it, fees included.
    mutating func settled(_ address: String, msat: Int64, feeSat: Int64, episode: String, day: String) {
        guard var o = owed[address] else { return }
        o.inFlightMsat = max(0, o.inFlightMsat - msat)
        owed[address] = o.msat == 0 && o.inFlightMsat == 0 ? nil : o
        let sats = msat / 1000 + max(feeSat, 0)
        paidPerEpisode[episode, default: 0] += sats
        paidPerDay[day, default: 0] += sats
    }

    /// The settle failed before money moved: it is owed again.
    mutating func failed(_ address: String, msat: Int64) {
        guard var o = owed[address] else { return }
        let back = min(msat, o.inFlightMsat)
        o.inFlightMsat -= back
        o.msat += back
        owed[address] = o
    }

    /// Drops what has been owed 30 days or more and is not in flight.
    /// Returns the addresses dropped, for the history line.
    @discardableResult
    mutating func dropOld(now: Int64) -> [String] {
        let cutoff = now - Self.leftoverDays * 86_400
        let old = owed.filter { $0.value.since <= cutoff && $0.value.inFlightMsat == 0 }.map(\.key)
        for a in old { owed[a] = nil }
        return old.sorted()
    }

    static func day(_ time: Int64) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = TimeZone(identifier: "UTC")
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(time)))
    }

    /// The comment a settle carries, cut to the service's limit.
    static func comment(show: String, episode: String, allowed: Int?) -> String? {
        guard let allowed, allowed > 0 else { return nil }
        let text = "Stream · \(show) · \(episode) · via Nostr Vault"
        return String(text.prefix(allowed))
    }
}
