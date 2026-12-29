import Combine
import Foundation

/// Streaming sats while listening (F4 design §4c-§4f). Off by default. The
/// player reports its position on every tick; this counts content time on
/// the media clock, owes each recipient its share (`ValueStreamLedger`),
/// and settles in batches from the built-in Cashu wallet
/// (`ValueStreamPayer`). Settles happen when a recipient is owed enough,
/// when an episode ends, after 10 minutes paused and when the app leaves
/// the foreground. Ledger and settings stay on this device (the day cap is
/// per device in v1). Each account has its own switch, and only pays for what
/// it listened to. Android twin `service/audio/ValueStreamService.kt`.
@MainActor
final class ValueStreamService: ObservableObject {
    static let shared = ValueStreamService()

    /// The device's rate and limits, with the switch of `account`.
    @Published var settings: ValueStreamLedger.Settings {
        didSet {
            if settings.enabled != oldValue.enabled, !following {
                if !ready { account = ZapPayer.activeAccountHex().lowercased() }
                var switches = ValueStreamSwitches.saved(defaults) ?? .init()
                switches.set(settings.enabled, account: account)
                switches.save(defaults)
                ready = !account.isEmpty
                ledger.adopt(account: account)
            }
            save()
        }
    }
    @Published private(set) var ledger: ValueStreamLedger
    /// Per-episode off switch from the ⚡ pill (S2-A), for the account that tapped it.
    @Published private var pausedEpisodes: Set<String> = []
    /// Why streaming isn't running for what's playing, for the pill.
    @Published private(set) var note: String?
    /// Sats paid today, fees included.
    var paidToday: Int64 { ledger.paidPerDay[ValueStreamLedger.day(Self.now())] ?? 0 }

    private struct Playing {
        var id: String
        var show: String
        var title: String
        var recipients: [ValueStreamLedger.Recipient]
        var lastElapsed: Double
        var lastWall: Date
    }

    private var playing: Playing?
    private var settling = false
    /// Goes up at a factory reset: a settle started before it pays and saves nothing more.
    private var turn = 0
    private var checkedAt = Date.distantPast
    private var pausedAt: Date?
    /// The account `settings` shows.
    private var account = ""
    /// Each account has its own switch on disk. Nothing is counted or paid before that.
    private var ready = false
    /// `settings` is changing because the account did, not because someone tapped the switch.
    private var following = false
    private var accountWatch: AnyCancellable?
    private let defaults: UserDefaults
    private static let ledgerKey = "valueStream.ledger"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var device = defaults.data(forKey: ValueStreamSwitches.settingsKey)
            .flatMap { try? JSONDecoder().decode(ValueStreamLedger.Settings.self, from: $0) } ?? .init()
        device.enabled = false   // `follow` turns it on for an account that has it on
        settings = device
        ledger = defaults.data(forKey: Self.ledgerKey)
            .flatMap { try? JSONDecoder().decode(ValueStreamLedger.self, from: $0) } ?? .init()
        ledger.dropOld(now: Self.now())
        follow()
        accountWatch = ConfigService.shared.activeAccountSwitches.sink { [weak self] _ in self?.follow() }
    }

    /// Shows the switch of the account in use. Called again before anything is counted or paid.
    /// Read from disk each time: removing an account takes its switch out there.
    private func follow() {
        let now = ZapPayer.activeAccountHex().lowercased()
        guard !now.isEmpty, now != account || !ready, let switches = ValueStreamSwitches.saved(defaults) else { return }
        ready = true
        account = now
        note = nil
        ledger.adopt(account: now)
        following = true
        settings.enabled = switches.isOn(now)
        following = false
    }

    func isPaused(_ id: String) -> Bool { pausedEpisodes.contains(ValueStreamLedger.key(account, id)) }

    func setPaused(_ id: String, _ paused: Bool) {
        let key = ValueStreamLedger.key(account, id)
        if paused { pausedEpisodes.insert(key) } else { pausedEpisodes.remove(key) }
    }

    static func now() -> Int64 { Int64(Date().timeIntervalSince1970) }

    // MARK: - From the player

    /// Every tick while playing, and once on pause/stop (`playing` false).
    func observe(_ track: PlayerTrack, elapsed: Double, rate: Double, playing isPlaying: Bool) {
        follow()
        guard track.podcast != nil || Self.songAuthor(track) != nil else { return }
        guard settings.enabled, ready else {
            // What plays while the switch is off is never counted, not even once it is on again.
            playing?.lastElapsed = elapsed
            playing?.lastWall = Date()
            return
        }
        if playing?.id != track.id { start(track, at: elapsed) }
        guard var p = playing else { return }
        let wall = Date().timeIntervalSince(p.lastWall)
        let seconds = ValueStreamLedger.contentSeconds(from: p.lastElapsed, to: elapsed, wall: wall,
                                                       rate: rate, playing: isPlaying)
        p.lastElapsed = elapsed
        p.lastWall = Date()
        p.recipients = ValueRecipients.updated(p.recipients, fresh: Self.recipients(for: track).1)
        playing = p
        if isPlaying { pausedAt = nil } else if pausedAt == nil { pausedAt = Date() }
        guard !isPaused(p.id), !p.recipients.isEmpty else { return }
        let ok = ledger.accrue(seconds: seconds, settings: settings, recipients: p.recipients,
                               episode: p.id, day: ValueStreamLedger.day(Self.now()), now: Self.now(), account: account)
        note = ok ? ValueRecipients.skippedLine(p.recipients) : "Cap reached: streaming stopped."
        if let since = pausedAt, Date().timeIntervalSince(since) >= 600 { settle(flush: true) } else { settle(flush: false) }
    }

    func ended(_ track: PlayerTrack) { if playing?.id == track.id { settle(flush: true) } }
    func leftForeground() { settle(flush: true) }

    private func start(_ track: PlayerTrack, at elapsed: Double) {
        if playing != nil { settle(flush: true) }
        let (show, recipients) = Self.recipients(for: track)
        playing = Playing(id: track.id, show: show, title: track.title, recipients: recipients,
                          lastElapsed: elapsed, lastWall: Date())
        note = recipients.isEmpty ? "No one here takes sats yet." : ValueRecipients.skippedLine(recipients)
        // `observe` picks their address up as soon as it loads.
        let nostr = NostrService.shared
        let missing = Self.people(for: track).filter { nostr.profiles[$0] == nil }
        if !missing.isEmpty { nostr.fetchMissingProfiles(for: missing) }
    }

    /// The accounts whose profiles say where to pay for `track`.
    private static func people(for track: PlayerTrack) -> [String] {
        if case .nostr(let key)? = track.podcast?.show { return PodcastNostrShowLoader.shared.show(key)?.hosts ?? [] }
        return songPeople(track)
    }

    /// Who a Nostr song pays: the people its split names, else its author.
    static func songPeople(_ track: PlayerTrack) -> [String] {
        guard case .nostrTrack(let address)? = track.source, let author = songAuthor(track) else { return [] }
        return SongValueSplit.payees(tags: NostrSongZapTags.tags(for: address))?.map(\.pubkey) ?? [author]
    }

    // MARK: - Who

    /// An RSS show's value block; a Nostr show's verified hosts' own
    /// `lud16` (never the show key's, Tron M1); a song's own split, else its author.
    static func recipients(for track: PlayerTrack) -> (show: String, [ValueStreamLedger.Recipient]) {
        let profiles = NostrService.shared.profiles
        if let podcast = track.podcast {
            switch podcast.show {
            case .feed(let url):
                let feed = PodcastFeedLoader.shared.feed(url)
                return (feed?.title ?? track.artist, ValueRecipients.forFeed(feed?.valueRecipients ?? []))
            case .nostr(let key):
                let show = PodcastNostrShowLoader.shared.show(key)
                let hosts = show?.hosts ?? []
                var lud16: [String: String] = [:]
                for h in hosts { if let a = profiles[h]?.lud16 { lud16[h] = a } }
                return (show?.title ?? track.artist,
                        ValueRecipients.forNostrShow(show: key, verifiedHosts: hosts, lud16: lud16))
            }
        }
        if case .nostrTrack(let address)? = track.source, let author = songAuthor(track) {
            var lud16: [String: String] = [:], names: [String: String] = [:]
            for person in songPeople(track) {
                guard let profile = profiles[person] else { continue }
                lud16[person] = profile.lud16
                names[person] = profile.bestName
            }
            return (track.artist, ValueRecipients.forSong(tags: NostrSongZapTags.tags(for: address), author: author,
                                                          lud16: lud16, names: names))
        }
        return (track.artist, [])
    }

    static func songAuthor(_ track: PlayerTrack) -> String? {
        guard case .nostrTrack(let address)? = track.source else { return nil }
        let parts = address.split(separator: ":")
        return parts.count >= 2 ? String(parts[1]).lowercased() : nil
    }

    // MARK: - Settle

    private func settle(flush: Bool) {
        follow()
        guard !settling, ready, let p = playing else { save(); return }
        let account = account
        let day = ValueStreamLedger.day(Self.now())
        // Only what this account owes, from its own wallet. The rest waits for the account that listened.
        let due = ledger.due(flush: flush, minSat: [:], account: account,
                             room: ledger.room(settings: settings, episode: p.id, day: day))
        // Nothing is being settled now, so whatever is in flight never got its
        // answer (the app stopped, or the wallet wasn't sure). Ask, at most once a minute.
        let unanswered = Date().timeIntervalSince(checkedAt) >= 60 ? ledger.inFlight : []
        guard !due.isEmpty || !unanswered.isEmpty else { save(); return }
        settling = true
        let turn = turn
        for d in due {
            ledger.markInFlight(d.address, msat: d.msat, sent: .init(episode: p.id, day: day, account: account))
        }
        save()
        Task {
            for address in unanswered {
                let answer = await ValueStreamPayer.check(ledger.sent?[address], accountHex: account)
                guard turn == self.turn else { return }
                ledger.apply(answer, to: address)
                save()
            }
            if !unanswered.isEmpty { checkedAt = Date() }
            for d in due {
                let outcome = await ValueStreamPayer.settle(
                    address: ValueStreamLedger.parts(d.address).address, msat: d.msat, show: p.show, episode: p.title,
                    accountHex: account,
                    willMelt: { [weak self] quote in
                        try await self?.melting(d.address, quote, turn: turn)
                    })
                guard turn == self.turn else { return }
                switch outcome {
                case .paid(let fee): ledger.settled(d.address, msat: d.msat, feeSat: fee, episode: p.id, day: day)
                case .notNow: ledger.failed(d.address, msat: d.msat)
                case .mayStillSettle: break
                }
                save()
            }
            settling = false
        }
    }

    /// Saved before the wallet pays, so a stopped app can still ask how it ended.
    /// Throws after a factory reset, and then the wallet doesn't pay.
    private func melting(_ address: String, _ quote: CashuMeltQuote, turn: Int) throws {
        guard turn == self.turn else { throw CancellationError() }
        ledger.melting(address, mint: quote.mint, quote: quote.id, feeSat: Int64(clamping: quote.feeReserve))
        save()
    }

    /// Factory Reset: streaming stops, and every account's switch, what it owes and
    /// the limits go, here and on disk. Whoever signs in next starts with it off.
    func forgetForReset() {
        turn += 1
        settling = false
        playing = nil
        pausedAt = nil
        checkedAt = .distantPast
        pausedEpisodes = []
        note = nil
        account = ""
        ready = false
        ledger = .init()
        following = true
        settings = .init()
        following = false
        ValueStreamSwitches.forgetAll(defaults)
        defaults.removeObject(forKey: Self.ledgerKey)
    }

    private func save() {
        // The old switch for all accounts stays as it was until it is converted, and is off after that.
        var device = settings
        device.enabled = false
        if ready, let data = try? JSONEncoder().encode(device) { defaults.set(data, forKey: ValueStreamSwitches.settingsKey) }
        if let data = try? JSONEncoder().encode(ledger) { defaults.set(data, forKey: Self.ledgerKey) }
    }
}
