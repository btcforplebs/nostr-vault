import Foundation

/// What this app run knows about each relay it talks to: whether a socket to
/// it is up, since when, the last error, how fast it answers, the NIP-42
/// sign-in state and a short log (Relays page plan A-O8,
/// RESEARCH/NV_RELAYS_PAGE_PLAN_2026_11_29.md §2-§4). Twin of Android's
/// `relay/RelayStatusBook.kt` (D-O8) and web's `net/relay-status.js` (W-O8).
///
/// Many clients hold sockets to the same relay (feed, DMs, look-ups, posts),
/// so a relay is online while any of them is open; the log notes the relay
/// going up and down, not each socket. Kept in memory only, never sent
/// anywhere.
///
/// Free of app types so `MediaLogicTests` can compile it; not thread-safe on
/// its own (`RelayStatusRecorder` locks around it).
struct RelayStatusBook {
    enum Link: Equatable { case offline, connecting, online }

    /// NIP-42: never asked, asked (challenge or auth-required seen), signed
    /// in on the open connection, or refused / not signed.
    enum SignIn: Equatable { case notAsked, asked, signedIn, refused }

    struct LogLine: Equatable {
        let at: Date
        let text: String
        var repeats: Int = 1
    }

    struct RelayStatus: Equatable {
        let key: String
        let url: String
        var link: Link = .offline
        var openSockets = 0
        var connectedSince: Date?
        var lastError: String?
        var lastErrorAt: Date?
        /// Last socket handshake (dial to open) or `RelayProbe` answer, from this device.
        var speedMs: Int?
        var signIn: SignIn = .notAsked
        /// The relay's words on a refused sign-in, or why it wasn't signed.
        var signInDetail: String?
        /// Oldest first, at most `logLines`.
        var log: [LogLine] = []
        var touched: Date = .distantPast
    }

    static let logLines = 100
    static let maxRelays = 300
    static let maxText = 300

    private let clock: () -> Date
    private let maxRelays: Int
    private var relays: [String: RelayStatus] = [:]
    private var dialing: [String: Int] = [:]

    init(clock: @escaping () -> Date = Date.init, maxRelays: Int = RelayStatusBook.maxRelays) {
        self.clock = clock
        self.maxRelays = maxRelays
    }

    /// One spelling per relay, the same as the Relays screens (`RelayMatrix.key`).
    static func key(_ url: String) -> String { RelayMatrix.key(url) }

    var all: [String: RelayStatus] { relays }

    subscript(url: String) -> RelayStatus? { relays[Self.key(url)] }

    // MARK: - Sockets

    /// A socket to `url` started dialling.
    mutating func dialing(_ url: String) {
        guard let (start, k) = current(url) else { return }
        var s = start
        defer { put(s) }
        dialing[k, default: 0] += 1
        if s.link == .offline { s.link = .connecting }
    }

    /// A socket to `url` opened after `handshakeMs`.
    mutating func opened(_ url: String, handshakeMs: Int?) {
        guard let (start, k) = current(url) else { return }
        var s = start
        defer { put(s) }
        undial(k)
        let now = clock()
        let first = s.openSockets == 0
        s.link = .online
        s.openSockets += 1
        if first { s.connectedSince = now }
        if let ms = handshakeMs, ms >= 0 { s.speedMs = ms }
        if first { s.logged(now, handshakeMs.map { "Connected · \($0) ms" } ?? "Connected") }
    }

    /// An open socket to `url` closed; `why` nil for our own close. When the
    /// last one closes the relay is offline, and a sign-in (which belongs to
    /// a connection) is over.
    mutating func closed(_ url: String, why: String?) {
        guard let (start, k) = current(url) else { return }
        var s = start
        defer { put(s) }
        guard s.openSockets > 0 else { return }
        let now = clock()
        s.openSockets -= 1
        if let why { s.lastError = Self.clip(why); s.lastErrorAt = now }
        guard s.openSockets == 0 else { return }
        s.link = (dialing[k] ?? 0) > 0 ? .connecting : .offline
        s.connectedSince = nil
        if s.signIn == .signedIn { s.signIn = .notAsked }
        s.logged(now, why.map { "Dropped: \(Self.clip($0))" } ?? "Closed")
    }

    /// A dial to `url` failed before it opened.
    mutating func failed(_ url: String, why: String) {
        guard let (start, k) = current(url) else { return }
        var s = start
        defer { put(s) }
        undial(k)
        let now = clock()
        if s.openSockets > 0 { s.link = .online }
        else { s.link = (dialing[k] ?? 0) > 0 ? .connecting : .offline }
        s.lastError = Self.clip(why)
        s.lastErrorAt = now
        s.logged(now, "Not answering: \(Self.clip(why))")
    }

    /// A dial that ended before reaching the socket (closed by us, blocked):
    /// no longer dialling, nothing logged.
    mutating func dialDropped(_ url: String) {
        guard let (start, k) = current(url) else { return }
        var s = start
        defer { put(s) }
        undial(k)
        if s.link == .connecting, (dialing[k] ?? 0) == 0, s.openSockets == 0 { s.link = .offline }
    }

    // MARK: - Speed check

    /// A `RelayProbe` answer: its speed, or why it didn't answer.
    mutating func probed(_ url: String, ms: Int) {
        guard let (start, _) = current(url) else { return }
        var s = start
        defer { put(s) }
        s.speedMs = ms
        s.logged(clock(), "Check: \(ms) ms")
    }

    mutating func probeFailed(_ url: String, why: String) {
        guard let (start, _) = current(url) else { return }
        var s = start
        defer { put(s) }
        let now = clock()
        s.lastError = Self.clip(why)
        s.lastErrorAt = now
        s.logged(now, "Check failed: \(Self.clip(why))")
    }

    // MARK: - Relay's words

    mutating func notice(_ url: String, _ text: String) {
        guard let (start, _) = current(url) else { return }
        var s = start
        defer { put(s) }
        s.logged(clock(), "Notice: \(Self.clip(text))")
    }

    /// A REQ closed with a reason (a plain end without words is not logged).
    /// `auth-required` means the relay asks us to sign in.
    mutating func subscriptionClosed(_ url: String, reason: String) {
        guard !reason.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        guard let (start, _) = current(url) else { return }
        var s = start
        defer { put(s) }
        if reason.hasPrefix("auth-required"), s.signIn == .notAsked { s.signIn = .asked }
        s.logged(clock(), "Closed: \(Self.clip(reason))")
    }

    mutating func postRefused(_ url: String, reason: String) {
        guard let (start, _) = current(url) else { return }
        var s = start
        defer { put(s) }
        let words = reason.trimmingCharacters(in: .whitespaces).isEmpty ? "Post refused" : "Post refused: \(Self.clip(reason))"
        s.logged(clock(), words)
    }

    // MARK: - Sign-in (NIP-42)

    /// The relay sent a challenge.
    mutating func signInAsked(_ url: String) {
        guard let (start, _) = current(url) else { return }
        var s = start
        defer { put(s) }
        guard s.signIn == .notAsked else { return }
        s.signIn = .asked
        s.logged(clock(), "Asked to sign in")
    }

    mutating func signedIn(_ url: String) {
        guard let (start, _) = current(url) else { return }
        var s = start
        defer { put(s) }
        guard s.signIn != .signedIn else { return }
        s.signIn = .signedIn
        s.signInDetail = nil
        s.logged(clock(), "Signed in")
    }

    mutating func signInRefused(_ url: String, why: String) {
        guard let (start, _) = current(url) else { return }
        var s = start
        defer { put(s) }
        s.signIn = .refused
        s.signInDetail = Self.clip(why)
        s.logged(clock(), "Sign-in refused: \(Self.clip(why))")
    }

    // MARK: - Frames

    /// Type of a frame worth recording, read from its first bytes; nil for
    /// EVENT, EOSE and the rest, so the feed's frames cost one prefix check.
    static func frameType(_ text: String) -> String? {
        let head = text.utf8.prefix(16)
        guard let quote = head.firstIndex(of: UInt8(ascii: "\"")),
              head.distance(from: head.startIndex, to: quote) <= 4 else { return nil }
        let rest = text.utf8[text.utf8.index(after: quote)...]
        for type in loggedTypes where rest.starts(with: (type + "\"").utf8) { return type }
        return nil
    }

    private static let loggedTypes = ["NOTICE", "CLOSED", "OK", "AUTH"]

    /// Any frame a relay sent: NOTICE, CLOSED with words, OK false and AUTH
    /// go in the book; everything else is skipped.
    mutating func frame(_ url: String, _ text: String) {
        guard let type = Self.frameType(text), let (_, json) = RelayFrame.parse(text) else { return }
        func at(_ i: Int) -> Any? { json.count > i ? json[i] : nil }
        switch type {
        case "NOTICE": notice(url, at(1) as? String ?? "")
        case "CLOSED": subscriptionClosed(url, reason: at(2) as? String ?? "")
        case "OK": if (at(2) as? Bool) == false { postRefused(url, reason: at(3) as? String ?? "") }
        case "AUTH": if let challenge = at(1) as? String, !challenge.isEmpty { signInAsked(url) }
        default: break
        }
    }

    // MARK: - Book-keeping

    private mutating func undial(_ key: String) {
        let n = (dialing[key] ?? 0) - 1
        if n > 0 { dialing[key] = n } else { dialing[key] = nil }
    }

    private func current(_ url: String) -> (RelayStatus, String)? {
        let k = Self.key(url)
        guard !k.isEmpty else { return nil }
        return (relays[k] ?? RelayStatus(key: k, url: url.trimmingCharacters(in: .whitespacesAndNewlines)), k)
    }

    private mutating func put(_ status: RelayStatus) {
        var status = status
        status.touched = clock()
        relays[status.key] = status
        trim()
    }

    /// Over `maxRelays`: forget the least recently touched relays with no
    /// open or dialling socket.
    private mutating func trim() {
        guard relays.count > maxRelays else { return }
        let idle = relays.values
            .filter { $0.openSockets == 0 && (dialing[$0.key] ?? 0) == 0 }
            .sorted { $0.touched < $1.touched }
        for status in idle.prefix(relays.count - maxRelays) { relays[status.key] = nil }
    }

    static func clip(_ text: String) -> String {
        let one = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return one.count > maxText ? String(one.prefix(maxText)) + "…" : one
    }
}

extension RelayStatusBook {
    /// A new line the same as one of the last `logFold` lines folds into it.
    static let logFold = 5

    /// Lines that differ only in their numbers ("Connected · 80 ms") count as the same line.
    static func sameLine(_ a: String, _ b: String) -> Bool {
        func shape(_ s: String) -> String { s.replacingOccurrences(of: "[0-9]+", with: "#", options: .regularExpression) }
        return shape(a) == shape(b)
    }

    /// `log` with `text` added: a repeat of one of the last `logFold` lines
    /// counts that line up and moves it to the end, with the newest words
    /// and time, so a relay going round the same few lines (Connected,
    /// Dropped, Not answering) keeps one line each. At most `logLines`.
    static func adding(_ text: String, at: Date, to log: [LogLine]) -> [LogLine] {
        var log = log
        for i in stride(from: log.count - 1, through: max(0, log.count - logFold), by: -1) where sameLine(log[i].text, text) {
            let repeats = log[i].repeats + 1
            log.remove(at: i)
            log.append(LogLine(at: at, text: text, repeats: repeats))
            return log
        }
        log.append(LogLine(at: at, text: text))
        if log.count > logLines { log.removeFirst(log.count - logLines) }
        return log
    }
}

private extension RelayStatusBook.RelayStatus {
    /// Adds a log line; a repeat of a recent line only counts it up.
    mutating func logged(_ at: Date, _ text: String) {
        log = RelayStatusBook.adding(text, at: at, to: log)
    }
}
