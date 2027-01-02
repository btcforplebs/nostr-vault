import Foundation

/// NIP-42 sign-in on the feed and post sockets (Relays page plan A-O9,
/// RESEARCH/NV_RELAYS_PAGE_PLAN_2026_11_29.md §4). Until now only the DM
/// read (`DMReadAuth`) and the own Vault answered a relay's AUTH; a paid
/// relay in your own list kept the feed empty and refused your posts
/// without a word. Twin of Android's `RelayAuthResponder.kt` (D-O9 #2808)
/// and web's `net/relay-auth.js` (W-O9 #2807).
///
/// The rules (Logen, via Tod 2026-11-29):
/// - Sign in only to relays in your own lists (Your relays + Messages, with
///   your Vaults). Never to look-up relays or a follow's relay.
/// - Automatically only when the key is in the app. A bunker account is
///   never prompted on its own: the relay shows "Asks to sign in" and the
///   relay page's "Sign in now" calls `signInNow`. A read-only account never
///   signs and is never shown as refused.
/// - One AUTH per connection, never a loop (DMReadAuth's rule): a relay that
///   turns the AUTH down, or refuses again after accepting it, is given up
///   on for this app run, and a signer that didn't sign is not asked again.
/// - A socket signs only as the account it was dialled for.
///
/// Results go into `RelayStatusRecorder`, and the REQs and EVENTs the relay
/// refused with "auth-required:" are sent again after its OK. Sockets made
/// with `WebSocketClient.answerRelayAuth()` feed every frame they send and
/// receive through a `RelayAuthLink`.
///
/// Free of app types (the app installs a `Policy` and a signer), so
/// `MediaLogicTests` compiles it.
final class RelayAuthResponder: @unchecked Sendable {
    static let shared = RelayAuthResponder()

    /// What the responder knows about the active account. Set on the main
    /// queue by `NostrService.installRelayAuth` whenever the config changes.
    struct Policy: Equatable {
        /// The active account's hex pubkey, or "".
        var account: String = ""
        /// `RelayStatusBook.key`s of the active account's own relays.
        var ownKeys: Set<String> = []
        /// The key is in the app: sign in without asking anyone.
        var signsSilently = false
        /// The account can sign at all (key or bunker): not read-only.
        var canSign = false
    }

    /// Signs a kind 22242 for `url` and `challenge` as `account`: the event's
    /// id and the whole `["AUTH", …]` frame, or nil (declined, no key, the
    /// account changed).
    typealias Signer = @Sendable (_ url: String, _ challenge: String, _ account: String) async -> (id: String, message: String)?

    private let lock = NSLock()
    private var policy = Policy()
    private var signer: Signer?
    private var links: [String: [Weak]] = [:]
    /// "account|relay key" pairs whose sign-in failed this app run.
    private var givenUp = Set<String>()
    /// "account|relay key": a DM read (`DMReadAuth`) was asked to sign in and
    /// the account doesn't sign by itself (bunker). "Sign in now" covers it.
    private var dmAsked = Set<String>()
    /// "account|relay key": a "Sign in now" tap the next DM read signs with, once.
    private var dmAllowed = Set<String>()
    /// Signs the DM read in now, or starts one that will (DMService installs it).
    private var dmSignIn: (@Sendable (_ url: String, _ account: String) -> Void)?

    private struct Weak {
        weak var link: RelayAuthLink?
        /// Compared without reading `link`, which would hold the link.
        let id: ObjectIdentifier
        init(_ link: RelayAuthLink) { self.link = link; id = ObjectIdentifier(link) }

        /// Still alive: keeps it in `alive` (freed by the caller after the
        /// unlock) and answers true. Freed: false.
        func take(into alive: inout [RelayAuthLink]) -> Bool {
            guard let link else { return false }
            alive.append(link)
            return true
        }
    }

    init() {}

    func install(signer: @escaping Signer) {
        lock.lock(); self.signer = signer; lock.unlock()
    }

    func update(_ policy: Policy) {
        lock.lock(); self.policy = policy; lock.unlock()
    }

    var currentPolicy: Policy {
        lock.lock(); defer { lock.unlock() }
        return policy
    }

    var currentSigner: Signer? {
        lock.lock(); defer { lock.unlock() }
        return signer
    }

    func isOwnRelay(_ url: String) -> Bool {
        let key = RelayStatusBook.key(url)
        lock.lock(); defer { lock.unlock() }
        return !key.isEmpty && policy.ownKeys.contains(key)
    }

    /// Whether this account signs in to `url` without anyone asking.
    func signsAutomatically(_ url: String) -> Bool {
        let key = RelayStatusBook.key(url)
        lock.lock(); defer { lock.unlock() }
        let account = policy.account
        return !account.isEmpty && policy.signsSilently && policy.ownKeys.contains(key)
            && !givenUp.contains("\(account)|\(key)")
    }

    /// The relay page shows "Sign in now": an own relay, an account that can
    /// sign, and an open connection with a challenge it hasn't answered.
    func canSignInNow(_ url: String) -> Bool {
        let key = RelayStatusBook.key(url)
        lock.lock()
        let id = "\(policy.account)|\(key)"
        let canSign = !policy.account.isEmpty && policy.canSign
        let allowed = canSign && policy.ownKeys.contains(key)
        let dm = canSign && dmAsked.contains(id)
        let open = (links[key] ?? []).compactMap(\.link)
        lock.unlock()
        return dm || (allowed && open.contains { $0.mayShowSignInNow })
    }

    /// The relay page's "Sign in now": sign in on every open connection to
    /// `url` that has a challenge waiting, asking a bunker if need be. Clears
    /// an earlier give-up for this relay (the user asked). True when at least
    /// one connection started signing.
    @discardableResult
    func signInNow(_ url: String) -> Bool {
        let key = RelayStatusBook.key(url)
        lock.lock()
        let p = policy
        let id = "\(p.account)|\(key)"
        let canSign = !p.account.isEmpty && p.canSign
        let allowed = canSign && p.ownKeys.contains(key)
        if allowed { givenUp.remove(id) }
        // The DM read's relays are your own too (DMReadAuth.mayAuth): the
        // one tap lets it sign once, now or on its next connection.
        let dm = canSign && dmAsked.remove(id) != nil
        if dm { dmAllowed.insert(id) }
        let dmSignIn = dm ? self.dmSignIn : nil
        let open = allowed ? (links[key] ?? []).compactMap(\.link) : []
        lock.unlock()
        var started = false
        for link in open where link.signInNow() { started = true }
        if let dmSignIn {
            dmSignIn(url, p.account)
            started = true
        }
        return started
    }

    /// A DM read was asked to sign in to `url` and didn't (bunker account).
    func dmReadAsked(account: String, url: String, signIn: @escaping @Sendable (_ url: String, _ account: String) -> Void) {
        let key = RelayStatusBook.key(url)
        guard !account.isEmpty, !key.isEmpty else { return }
        lock.lock()
        dmAsked.insert("\(account)|\(key)")
        dmSignIn = signIn
        lock.unlock()
    }

    /// True once after "Sign in now" for this DM relay: the DM read may sign.
    func takeDMReadAllowance(account: String, url: String) -> Bool {
        let key = RelayStatusBook.key(url)
        lock.lock(); defer { lock.unlock() }
        return dmAllowed.remove("\(account)|\(key)") != nil
    }

    func giveUp(account: String, url: String) {
        guard !account.isEmpty else { return }
        let key = RelayStatusBook.key(url)
        lock.lock(); givenUp.insert("\(account)|\(key)"); lock.unlock()
    }

    func register(_ link: RelayAuthLink, url: String) {
        let key = RelayStatusBook.key(url)
        let id = ObjectIdentifier(link)
        // Reading a weak link holds it; if that read is its last owner, it
        // is freed when `alive` goes, after the unlock (see `release`).
        var alive: [RelayAuthLink] = []
        lock.lock()
        var list = (links[key] ?? []).filter { $0.id != id && $0.take(into: &alive) }
        list.append(Weak(link))
        links[key] = list
        lock.unlock()
        withExtendedLifetime(alive) {}
    }

    /// Called from `RelayAuthLink.deinit`. Matches by identity and never
    /// frees a link inside the lock: a link freed there ran its deinit, which
    /// called this again and waited on the lock its own thread held. Every
    /// thread after it waited too, the main thread included (LogePhone
    /// 0x8BADF00D "stuck (deadlock)" on return, 12-07 and 12-09).
    func release(_ link: RelayAuthLink) {
        let id = ObjectIdentifier(link)
        var alive: [RelayAuthLink] = []
        lock.lock()
        for (key, list) in links {
            let kept = list.filter { $0.id != id && $0.take(into: &alive) }
            links[key] = kept.isEmpty ? nil : kept
        }
        lock.unlock()
        withExtendedLifetime(alive) {}
    }

    /// Tests only: entries held for `url`, freed links included.
    func linkCount(_ url: String) -> Int {
        let key = RelayStatusBook.key(url)
        lock.lock(); defer { lock.unlock() }
        return links[key]?.count ?? 0
    }

    /// Tests only.
    func reset() {
        lock.lock()
        policy = Policy(); signer = nil; links = [:]; givenUp = []
        dmAsked = []; dmAllowed = []; dmSignIn = nil
        lock.unlock()
    }
}

/// One socket's NIP-42 glue, shared by its receive callback, its senders and
/// the signer. `newSocket` starts a fresh state for each socket dialled.
final class RelayAuthLink: @unchecked Sendable {
    private let responder: RelayAuthResponder
    private let recorder: RelayStatusRecorder
    private let send: (String) -> Void
    private let lock = NSLock()
    private var state = RelayAuthState()
    /// Bumped by `newSocket` and `closed`; a signature for an older socket is dropped.
    private var connection = 0
    private var url = ""
    /// The account this socket was dialled for.
    private var account = ""
    /// Events a Create tap already asked the signer for on this socket: one ask each.
    private var askedFor = Set<String>()

    init(responder: RelayAuthResponder = .shared, recorder: RelayStatusRecorder = .shared, send: @escaping (String) -> Void) {
        self.responder = responder
        self.recorder = recorder
        self.send = send
    }

    deinit { responder.release(self) }

    /// A new socket to `url` is being dialled. URLSession may queue frames
    /// sent before the handshake, and they ride this socket: so from the dial.
    func newSocket(url: String) {
        lock.lock()
        state = RelayAuthState()
        askedFor = []
        connection += 1
        self.url = url
        account = responder.currentPolicy.account
        lock.unlock()
        responder.register(self, url: url)
    }

    /// Our own disconnect: nothing waits on this socket any more.
    func closed() {
        lock.lock()
        state = RelayAuthState()
        connection += 1
        lock.unlock()
    }

    /// Never send `id` again after a sign-in (`RelayAuthState.forget`).
    func forget(_ id: String) {
        lock.lock(); state.forget(id); lock.unlock()
    }

    /// The relay accepted this socket's sign-in.
    var isSignedIn: Bool {
        lock.lock(); defer { lock.unlock() }
        return state.isAccepted
    }

    /// The account this socket signed in as (or is signing in as), else nil.
    var signedAccount: String? {
        lock.lock(); defer { lock.unlock() }
        return state.hasSigned ? account : nil
    }

    /// A frame this client sends: REQs and EVENTs are kept for a resend, CLOSE forgets one.
    func sent(_ text: String) {
        guard RelayAuthState.isKept(text) else { return }
        lock.lock(); state.sent(text); lock.unlock()
    }

    /// A frame from the relay; only AUTH, CLOSED and OK are read.
    func receive(_ text: String) {
        guard RelayAuthState.isRead(text), let frame = RelayFrame.parse(text) else { return }
        let url = currentURL
        let auto = { [responder] in responder.signsAutomatically(url) }
        lock.lock()
        let step = state.receive(type: frame.type, json: frame.json, auto: auto)
        let conn = connection
        lock.unlock()
        apply(step, conn: conn)
    }

    /// True while the relay refused `id` for sign-in and this socket is still
    /// signing in: the caller keeps waiting for the answer to the resend.
    func awaitsRetry(_ id: String) -> Bool {
        let url = currentURL
        let auto = { [responder] in responder.signsAutomatically(url) }
        lock.lock(); defer { lock.unlock() }
        return state.awaitsRetry(id, auto: auto)
    }

    /// The caller reads a refusal of `id` (`RelayAuthState.takeRefusal`).
    func takeRefusal(_ id: String) -> Bool {
        let url = currentURL
        let auto = { [responder] in responder.signsAutomatically(url) }
        lock.lock(); defer { lock.unlock() }
        return state.takeRefusal(id, auto: auto)
    }

    /// `RelayAuthState.holdsPublish`.
    func holdsPublish(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return state.holdsPublish(id)
    }

    var mayShowSignInNow: Bool {
        lock.lock(); defer { lock.unlock() }
        return state.maySignManually
    }

    func signInNow() -> Bool {
        lock.lock()
        let step = state.signManually()
        let conn = connection
        lock.unlock()
        guard case .sign = step else { return false }
        apply(step, conn: conn)
        return true
    }

    /// A group Create tap (`GroupCreateSignIn`): the relay refused event `id`
    /// until we sign in, so sign in on this socket alone, asking the signer
    /// app once. Only for an account that signs through a signer (one with
    /// its key in the app signed in by itself already), on a relay in its
    /// lists, as the account this socket was dialled for. True when it started.
    func signInForRefused(_ id: String) -> Bool {
        let url = currentURL
        let p = responder.currentPolicy
        guard !p.account.isEmpty, p.canSign, !p.signsSilently, responder.isOwnRelay(url) else { return false }
        lock.lock()
        guard account == p.account, state.waitsForSignIn(id), askedFor.insert(id).inserted else { lock.unlock(); return false }
        let step = state.signManually()
        let conn = connection
        lock.unlock()
        guard case .sign = step else { return false }
        apply(step, conn: conn)
        return true
    }

    /// Where this socket's sign-in stands, for a wait on `signInForRefused`.
    var signInProgress: RelayAuthState.SignInProgress {
        lock.lock(); defer { lock.unlock() }
        return state.signInProgress
    }

    private var currentURL: String {
        lock.lock(); defer { lock.unlock() }
        return url
    }

    private func abortSign(conn: Int) {
        lock.lock()
        if conn == connection { state.signAborted() }
        lock.unlock()
    }

    private func finishSign(_ signed: (id: String, message: String)?, conn: Int, who: String) {
        lock.lock()
        guard conn == connection else { lock.unlock(); return }
        guard let signed else {
            // The account switched while signing: not a failure of this one.
            let next = responder.currentPolicy.account != who ? RelayAuthState.Step.none : state.signFailed()
            if case .none = next { state.signAborted() }
            lock.unlock()
            apply(next, conn: conn)
            return
        }
        state.authSent(id: signed.id)
        lock.unlock()
        send(signed.message)
    }

    private func apply(_ step: RelayAuthState.Step, conn: Int) {
        lock.lock()
        let who = account, url = self.url
        lock.unlock()
        switch step {
        case .none:
            return
        case .sign(let challenge):
            let responder = self.responder
            Task { [weak self] in
                guard let self else { return }
                // A socket dialled for another account (or none) never signs
                // and never gives anyone up: back to Idle, quiet.
                // Nor does a relay that left the account's lists meanwhile
                // (a cancelled group join): the AUTH would name us to it.
                guard !who.isEmpty, responder.currentPolicy.account == who, responder.isOwnRelay(url),
                      let signer = responder.currentSigner else {
                    self.abortSign(conn: conn)
                    return
                }
                let signed = await signer(url, challenge, who)
                guard responder.isOwnRelay(url) else {
                    self.abortSign(conn: conn)
                    return
                }
                self.finishSign(signed, conn: conn, who: who)
            }
        case .resend(let frames):
            recorder.signedIn(url)
            #if DEBUG
            print("RelayAuth: signed in to \(url): sending \(frames.count) refused frame(s) again")
            #endif
            frames.forEach(send)
        case .giveUp(let why, let byRelay):
            // Not signed (no key, signer declined) stays "Asks to sign in":
            // the relay never said no.
            if byRelay { recorder.signInRefused(url, why: why) }
            #if DEBUG
            print("RelayAuth: sign-in to \(url) given up: \(why)")
            #endif
            responder.giveUp(account: who, url: url)
        }
    }
}

/// The NIP-42 answer on one socket, free of signing so plain unit tests run
/// it. Feed it every REQ / EVENT / CLOSE sent (`sent`) and every AUTH /
/// CLOSED / OK received (`receive`).
struct RelayAuthState {
    enum Step: Equatable {
        case none
        /// Sign a kind 22242 for this challenge, then `authSent` its id (or `signFailed`).
        case sign(challenge: String)
        /// The relay accepted the AUTH: send these refused frames again.
        case resend([String])
        /// Stop signing in to this relay for the app run. `byRelay`: the
        /// relay said no; false when we never signed (no key, signer
        /// declined), which leaves the relay at "Asks to sign in".
        case giveUp(String, byRelay: Bool)
    }

    private enum Phase: Equatable {
        case idle, signing, sent(String), accepted
        /// `refused`: the relay said no (a manual retry won't help on this socket).
        case done(refused: Bool)
    }

    static let keep = 200

    private(set) var challenge: String?
    private var phase = Phase.idle
    /// REQ sub id or EVENT id -> the frame; `order` oldest first, at most `keep`.
    private var frames: [String: String] = [:]
    private var order: [String] = []
    private var waiting: [String] = []
    /// EVENT ids sent again after the AUTH's OK whose own OK hasn't come:
    /// a post's timeout keeps waiting for it (`awaitsRetry`).
    private var resent: Set<String> = []
    /// Every REQ sub id and EVENT id sent again after a sign-in.
    private var resentAny: Set<String> = []
    /// Ids refused with "auth-required:" whose CLOSED / OK false the caller
    /// hasn't read yet (`takeRefusal`). The caller reads frames later than this
    /// state does, so the AUTH's OK may already be in when it gets there.
    private var unread: Set<String> = []

    init() {}

    /// Signing, sent or accepted: this socket carries an identity.
    var hasSigned: Bool {
        switch phase {
        case .signing, .sent, .accepted: return true
        default: return false
        }
    }

    /// The relay accepted this socket's AUTH.
    var isAccepted: Bool { phase == .accepted }

    /// "Sign in now" would do something on this socket.
    var maySignManually: Bool {
        challenge != nil && (phase == .idle || phase == .done(refused: false))
    }

    /// Where the socket's sign-in stands, as a waiting caller reads it.
    enum SignInProgress: Equatable {
        /// Not signing and never signed.
        case none
        /// Waiting for the signer, or for the relay's OK to the AUTH.
        case signing
        case signedIn
        /// The signer declined or gave up.
        case notSigned
        /// The relay said no to the AUTH, or refused again after accepting it.
        case refused
    }

    var signInProgress: SignInProgress {
        switch phase {
        case .idle: return .none
        case .signing, .sent: return .signing
        case .accepted: return .signedIn
        case .done(let refused): return refused ? .refused : .notSigned
        }
    }

    /// The relay refused `id` with "auth-required" and it waits for a sign-in.
    func waitsForSignIn(_ id: String) -> Bool { waiting.contains(id) }

    mutating func sent(_ text: String) {
        if text.hasPrefix("[\"EVENT\"") {
            guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [Any],
                  json.count >= 2, let event = json[1] as? [String: Any], let id = event["id"] as? String else { return }
            keep(id, text)
        } else if let subId = Self.subId(text, prefix: "[\"REQ\",") {
            keep(subId, text)
        } else if let subId = Self.subId(text, prefix: "[\"CLOSE\",") {
            frames[subId] = nil
            order.removeAll { $0 == subId }
            waiting.removeAll { $0 == subId }
            resentAny.remove(subId)
            unread.remove(subId)
        }
    }

    mutating func receive(type: String, json: [Any], auto: () -> Bool) -> Step {
        func str(_ i: Int) -> String? { json.count > i ? json[i] as? String : nil }
        switch type {
        case "AUTH":
            guard let value = str(1), !value.isEmpty, phase == .idle else { return .none }
            challenge = value
            return startIfAllowed(auto)
        case "CLOSED":
            return refused(str(1), reason: str(2), auto: auto)
        case "OK":
            let accepted = json.count > 2 ? (json[2] as? Bool) : nil
            if case .sent(let authId) = phase, str(1) == authId {
                guard accepted == true else {
                    phase = .done(refused: true)
                    let note = str(3) ?? ""
                    return .giveUp(note.isEmpty ? "refused" : "refused: \(note)", byRelay: true)
                }
                phase = .accepted
                let again = waiting.compactMap { frames[$0] }
                resent = Set(waiting.filter { frames[$0]?.hasPrefix("[\"EVENT\"") == true })
                resentAny.formUnion(waiting.filter { frames[$0] != nil })
                waiting = []
                return .resend(again)
            }
            // The resent post's answer: its caller reads it next.
            if let id = str(1) { resent.remove(id) }
            if accepted == false { return refused(str(1), reason: str(3), auto: auto) }
            return .none
        default:
            return .none
        }
    }

    /// The sender gave up on `id` (an EVENT or REQ): it must not go out again
    /// when a later sign-in is accepted (groups: a send, join or leave that
    /// already showed as failed).
    mutating func forget(_ id: String) {
        resent.remove(id)
        resentAny.remove(id)
        unread.remove(id)
        frames[id] = nil
        order.removeAll { $0 == id }
        waiting.removeAll { $0 == id }
    }

    mutating func authSent(id: String) {
        if phase == .signing { phase = .sent(id) }
    }

    /// Signing was not tried (the socket belongs to another account): back to Idle, no give-up.
    mutating func signAborted() {
        if phase == .signing { phase = .idle }
    }

    mutating func signFailed() -> Step {
        guard phase == .signing else { return .none }
        phase = .done(refused: false)
        return .giveUp("not signed", byRelay: false)
    }

    /// "Sign in now": a challenge is here and this socket hasn't signed or been refused.
    mutating func signManually() -> Step {
        guard let challenge, maySignManually else { return .none }
        phase = .signing
        return .sign(challenge: challenge)
    }

    /// The caller reads the relay's refusal of `id` (a CLOSED, or an OK
    /// false). True: not the answer, the resend's answer is coming. Each
    /// "auth-required" refusal is taken once, so a refusal of the resend
    /// itself still ends the read.
    mutating func takeRefusal(_ id: String, auto: () -> Bool) -> Bool {
        let wasUnread = unread.remove(id) != nil
        if awaitsRetry(id, auto: auto) { return true }
        // Signed in and sent again before the caller got here.
        return wasUnread && resentAny.contains(id)
    }

    /// A post's timeout holds past its 10 s: a sign-in is under way for
    /// `id`, or `id` was sent again and its OK hasn't come. Not while the
    /// challenge is still missing: a relay that never sends AUTH fails at 10 s.
    func holdsPublish(_ id: String) -> Bool {
        if resent.contains(id) { return true }
        guard waiting.contains(id) else { return false }
        switch phase {
        case .signing, .sent: return true
        default: return false
        }
    }

    func awaitsRetry(_ id: String, auto: () -> Bool) -> Bool {
        // Signed in and sent again: its OK is on its way.
        if resent.contains(id) { return true }
        guard waiting.contains(id) else { return false }
        switch phase {
        case .signing, .sent: return true
        // Refused before the challenge came: it is on its way.
        case .idle: return challenge == nil && auto()
        default: return false
        }
    }

    private mutating func refused(_ id: String?, reason: String?, auto: () -> Bool) -> Step {
        guard let id, let reason, AuthRequired.asks(reason), frames[id] != nil else { return .none }
        switch phase {
        case .accepted:
            phase = .done(refused: true)
            return .giveUp("still refused after sign-in: \(reason)", byRelay: true)
        case .done(let refused):
            // The signer didn't sign (the relay never said no): held as in
            // Idle, so the next Create tap can ask again on this connection
            // (Tron, #4561). A relay that refused the sign-in isn't asked again.
            if !refused, !waiting.contains(id) { waiting.append(id); unread.insert(id) }
            return .none
        case .idle, .signing, .sent:
            if !waiting.contains(id) { waiting.append(id) }
            unread.insert(id)
            return startIfAllowed(auto)
        }
    }

    /// `auto` is asked last: it reads the account's lists and signer.
    private mutating func startIfAllowed(_ auto: () -> Bool) -> Step {
        guard phase == .idle, let challenge, auto() else { return .none }
        phase = .signing
        return .sign(challenge: challenge)
    }

    private mutating func keep(_ id: String, _ text: String) {
        if frames[id] != nil { order.removeAll { $0 == id } }
        frames[id] = text
        order.append(id)
        while order.count > Self.keep {
            let oldest = order.removeFirst()
            frames[oldest] = nil
            resentAny.remove(oldest)
            unread.remove(oldest)
        }
    }

    /// The sub id of a REQ / CLOSE frame, read without parsing the filters.
    static func subId(_ text: String, prefix: String) -> String? {
        guard text.hasPrefix(prefix) else { return nil }
        var rest = text.dropFirst(prefix.count).drop { $0 == " " }
        guard rest.first == "\"" else { return nil }
        rest = rest.dropFirst()
        guard let end = rest.firstIndex(where: { $0 == "\"" || $0 == "\\" }), rest[end] == "\"" else {
            // An escaped id: read it properly.
            guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [Any] else { return nil }
            return json.count > 1 ? json[1] as? String : nil
        }
        return String(rest[..<end])
    }

    /// A sent frame worth reading: REQ, EVENT or CLOSE (one prefix check for the rest).
    static func isKept(_ text: String) -> Bool {
        text.hasPrefix("[\"REQ\"") || text.hasPrefix("[\"EVENT\"") || text.hasPrefix("[\"CLOSE\"")
    }

    /// A received frame worth reading: AUTH, CLOSED or OK.
    static func isRead(_ text: String) -> Bool {
        text.hasPrefix("[\"AUTH\"") || text.hasPrefix("[\"CLOSED\"") || text.hasPrefix("[\"OK\"")
    }
}
