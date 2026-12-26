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
        /// Named in a song's split, with no lightning address known: `address` is their pubkey.
        var lacksAddress: Bool { !payable && pubkey != nil && address == pubkey }
    }

    struct Owed: Codable, Equatable {
        var msat: Int64 = 0
        var since: Int64
        /// A settle went to the mint and hasn't come back (wallet §4 risk 3).
        var inFlightMsat: Int64 = 0
    }

    /// A settle that is out, with what it takes to ask the mint about it
    /// later (the app can stop before the answer arrives).
    struct Sent: Codable, Equatable {
        var episode: String
        var day: String
        var account: String
        /// Set just before the wallet pays; nil means no sats have moved.
        var mint: String?
        var quote: String?
        /// The most the mint may charge for it.
        var feeSat: Int64 = 0
    }

    static let floorSats: Int64 = 50
    static let maxFeeShare = 0.10
    static let leftoverDays: Int64 = 30

    var owed: [String: Owed] = [:]
    /// Paid, fees included, per episode id and per UTC day ("2026-12-05").
    var paidPerEpisode: [String: Int64] = [:]
    var paidPerDay: [String: Int64] = [:]
    /// What is in flight, per address. Optional: older ledgers don't have it.
    var sent: [String: Sent]?
    /// Each person's sub-msat remainder, so short ticks add up. Kept apart:
    /// one shared remainder handed an unpayable person's share, and most of a
    /// small share, to everyone else. Optional: older ledgers don't have it.
    var carry: [String: Double]?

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
                         episode: String, day: String, now: Int64, account: String = "") -> Bool {
        guard settings.enabled, seconds > 0 else { return true }
        guard !capped(settings: settings, episode: episode, day: day, account: account) else { return false }
        let msat = Double(settings.satsPerMinute) * 1000 * seconds / 60
        let parts = Self.shares(msat, recipients: Self.payees(recipients, account: account))
        var rest = carry ?? [:]
        for (address, m) in parts {
            let share = m + (rest[address] ?? 0)
            let whole = Int64(share)
            rest[address] = share - Double(whole)
            guard whole > 0 else { continue }
            owed[address, default: Owed(since: now)].msat += whole
        }
        carry = rest
        return true
    }

    /// What another account owes doesn't count until it pays: it may never do so.
    func capped(settings: Settings, episode: String, day: String, account: String = "") -> Bool {
        let owes = owed.reduce(0) { sum, o in
            sum + o.value.inFlightMsat + (Self.parts(o.key).account == account.lowercased() ? o.value.msat : 0)
        } / 1000
        return (paidPerEpisode[episode] ?? 0) + owes >= Int64(settings.capPerEpisode)
            || (paidPerDay[day] ?? 0) + owes >= Int64(settings.capPerDay)
    }

    var owedTotal: Int64 { owed.values.reduce(0) { $0 + $1.msat + $1.inFlightMsat } }

    // MARK: - Whose sats

    /// What `owed`, `carry` and `sent` are kept under: the lightning address,
    /// and the account that listened. Only that account ever pays it.
    static func key(_ account: String, _ address: String) -> String {
        account.isEmpty ? address : account.lowercased() + "|" + address
    }

    /// The account and the lightning address in a key. No account: from before they were kept apart.
    static func parts(_ key: String) -> (account: String, address: String) {
        guard let bar = key.firstIndex(of: "|") else { return ("", key) }
        return (String(key[..<bar]), String(key[key.index(after: bar)...]))
    }

    /// `recipients` as `account` pays them, for `accrue`.
    static func payees(_ recipients: [Recipient], account: String) -> [Recipient] {
        recipients.map { r in
            var r = r
            r.address = key(account, r.address)
            return r
        }
    }

    /// Gives what was owed before accounts were kept apart to the account that
    /// sent it, else to `account`, the one that would have paid it.
    mutating func adopt(account: String) {
        guard !account.isEmpty else { return }
        for old in Set(owed.keys).union((carry ?? [:]).keys) where Self.parts(old).account.isEmpty {
            let new = Self.key(sent?[old]?.account ?? account, old)
            if let o = owed.removeValue(forKey: old) { owed[new] = o }
            if let c = carry?.removeValue(forKey: old) { carry?[new] = c }
            if let s = sent?.removeValue(forKey: old) { sent?[new] = s }
        }
    }

    /// Whole sats both limits still allow, with everything in flight counted as paid.
    func room(settings: Settings, episode: String, day: String) -> Int64 {
        let out = owed.values.reduce(0) { $0 + $1.inFlightMsat } / 1000
        return max(0, min(Int64(settings.capPerDay) - (paidPerDay[day] ?? 0),
                          Int64(settings.capPerEpisode) - (paidPerEpisode[episode] ?? 0)) - out)
    }

    // MARK: - Settle

    /// Recipients to pay now, with the msat to send (whole sats). `minSat`
    /// is each address's LNURL `minSendable` in sats, when known. Only what
    /// `account` owes, under the keys it is kept by, and never more than
    /// `room` sats together: what another account paid today counts too.
    func due(flush: Bool, minSat: [String: Int64], account: String = "", room: Int64 = .max) -> [(address: String, msat: Int64)] {
        var room = room
        return owed.sorted { $0.key < $1.key }.compactMap { address, o in
            guard o.inFlightMsat == 0, Self.parts(address).account == account.lowercased() else { return nil }
            let sats = Swift.min(o.msat / 1000, room)
            let min = max(minSat[address] ?? 1, 1)
            let threshold = flush ? min : max(min, Self.floorSats)
            guard sats >= threshold else { return nil }
            room -= sats
            return (address, sats * 1000)
        }
    }

    /// True when the mint's fee reserve is too big a share of a settle.
    static func feeTooHigh(amountSat: Int64, feeReserveSat: Int64) -> Bool {
        Double(feeReserveSat) > Double(amountSat) * maxFeeShare
    }

    mutating func markInFlight(_ address: String, msat: Int64, sent out: Sent? = nil) {
        guard var o = owed[address], o.msat >= msat else { return }
        o.msat -= msat
        o.inFlightMsat += msat
        owed[address] = o
        if let out { sent = (sent ?? [:]).merging([address: out]) { $1 } }
    }

    /// The wallet is about to pay this quote.
    mutating func melting(_ address: String, mint: String, quote: String, feeSat: Int64) {
        sent?[address]?.mint = mint
        sent?[address]?.quote = quote
        sent?[address]?.feeSat = feeSat
    }

    /// Addresses with a settle out.
    var inFlight: [String] { owed.filter { $0.value.inFlightMsat > 0 }.map(\.key).sorted() }

    /// What the mint says about a quote (NUT-05), when it says anything clear.
    enum QuoteState: Equatable { case paid, unpaid }

    enum Answer: Equatable {
        case paid
        /// Nothing was paid and nothing will be: owed again.
        case notPaid
        /// Over, but nobody can say how it ended: from before settles kept
        /// their quote, or its wallet is gone. Cleared and not owed again, so
        /// it can't be paid twice.
        case overUnknown
        /// Still out, or nobody answered. Stays in flight.
        case unclear
    }

    /// How a settle ended, from the wallet's own journal and the mint.
    /// - `openQuotes`: quotes of the wallet's melts that aren't closed.
    /// - `meltsOpen`: some melt's outcome is still unknown to the wallet.
    /// The wallet closes a melt only once it is sure, so "unpaid" counts only
    /// when the wallet has none open for that quote.
    static func answer(for sent: Sent?, openQuotes: Set<String>, meltsOpen: Bool, state: QuoteState?) -> Answer {
        guard let sent else { return meltsOpen ? .unclear : .overUnknown }
        guard let quote = sent.quote else { return meltsOpen ? .unclear : .notPaid }
        switch state {
        case .paid: return .paid
        case .unpaid: return openQuotes.contains(quote) ? .unclear : .notPaid
        case nil: return .unclear
        }
    }

    /// The same once the wallet that paid no longer exists (its account was
    /// removed), so only the mint can say. "Unpaid" isn't owed again: that
    /// wallet can't be asked whether its payment was still on its way.
    static func answerWithoutWallet(for sent: Sent?, state: QuoteState?) -> Answer {
        guard let sent else { return .overUnknown }
        guard sent.quote != nil else { return .notPaid }
        switch state {
        case .paid: return .paid
        case .unpaid: return .overUnknown
        case nil: return .unclear
        }
    }

    /// Applies an answer to everything in flight for `address`.
    mutating func apply(_ answer: Answer, to address: String) {
        guard let msat = owed[address]?.inFlightMsat, msat > 0 else { return }
        switch answer {
        case .unclear: break
        case .notPaid: failed(address, msat: msat)
        case .paid:
            guard let out = sent?[address] else { return }
            settled(address, msat: msat, feeSat: out.feeSat, episode: out.episode, day: out.day)
        case .overUnknown:
            owed[address]?.inFlightMsat = 0
            if owed[address]?.msat == 0 { owed[address] = nil }
        }
    }

    /// The settle came back paid: count it, fees included.
    mutating func settled(_ address: String, msat: Int64, feeSat: Int64, episode: String, day: String) {
        guard var o = owed[address] else { return }
        o.inFlightMsat = max(0, o.inFlightMsat - msat)
        owed[address] = o.msat == 0 && o.inFlightMsat == 0 ? nil : o
        sent?[address] = nil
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
        sent?[address] = nil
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

    // MARK: - Asking the mint

    static func quoteURL(mint: String, quote: String) -> URL? {
        guard !quote.isEmpty,
              let id = quote.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~")))
        else { return nil }
        return URL(string: (mint.hasSuffix("/") ? String(mint.dropLast()) : mint) + "/v1/melt/quote/bolt11/" + id)
    }

    /// Paid or unpaid only when the reply is about this quote and says so.
    /// PENDING and anything unreadable are no answer.
    static func quoteState(_ data: Data, quote: String) -> QuoteState? {
        guard let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              reply["quote"] as? String == quote else { return nil }
        switch (reply["state"] as? String)?.uppercased() {
        case "PAID": return .paid
        case "UNPAID": return .unpaid
        default: return nil
        }
    }
}
