import Foundation
import Combine
import CryptoKit
import Security

/// TLS for hosts a public certificate can't cover: this device's own relay
/// and relays on the local network, which use self-signed certificates.
/// Loopback is trusted as is. A LAN host's certificate is pinned the first
/// time it is seen and must match after that, so another device on the same
/// Wi-Fi can't stand in for it; one the system also accepts still gets the
/// normal check. Everything else gets default handling.
///
/// A relay that comes back with a new certificate (its Mac was reset or
/// reinstalled) is refused, logged, and listed under Settings › Relays ›
/// Fixes, where Trust New forgets the old one. Reset App forgets them all.
enum LocalTLSTrust {
    /// Posted on the main queue when a pinned host presents another certificate.
    static let certificateChanged = Notification.Name("LocalTLSCertificateChanged")

    private static let pinsKey = "localTLSPins"
    private static let pins = LocalTLSPins(
        load: { UserDefaults.standard.dictionary(forKey: pinsKey) as? [String: String] ?? [:] },
        save: { pins in
            if let pins { UserDefaults.standard.set(pins, forKey: pinsKey) }
            else { UserDefaults.standard.removeObject(forKey: pinsKey) }
        })

    /// host:port of relays refused this session for a changed certificate.
    static var refusedHosts: [String] { pins.refusedHosts }

    /// Forgets the saved certificate for `hostPort`; the next one is trusted.
    static func forget(_ hostPort: String) { pins.forget(hostPort) }

    /// Forgets every saved certificate (Reset App).
    static func forgetAll() { pins.forgetAll() }

    static func handle(_ challenge: URLAuthenticationChallenge,
                       completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = space.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        switch LocalTLSPolicy.kind(of: space.host) {
        case .public:
            completionHandler(.performDefaultHandling, nil)
        case .loopback:
            completionHandler(.useCredential, URLCredential(trust: trust))
        case .lan:
            guard let fingerprint = leafFingerprint(trust) else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            let key = "\(space.host.lowercased()):\(space.port)"
            if case .refused(let firstTime) = pins.check(key, fingerprint: fingerprint) {
                if firstTime {
                    RelayProcessManager.shared.addLog(
                        "Refused \(key): its certificate is not the one this app saved. If that relay was reset or reinstalled, trust the new one in Settings › Relays › Fixes.",
                        level: "WARN")
                    DispatchQueue.main.async {
                        NotificationCenter.default.post(name: certificateChanged, object: nil)
                    }
                }
                completionHandler(.cancelAuthenticationChallenge, nil)
            } else if SecTrustEvaluateWithError(trust, nil) {
                // Pinned, and the system trusts it too: keep its normal check.
                completionHandler(.performDefaultHandling, nil)
            } else {
                completionHandler(.useCredential, URLCredential(trust: trust))
            }
        }
    }

    /// SHA-256 of the server's leaf certificate, hex.
    private static func leafFingerprint(_ trust: SecTrust) -> String? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else { return nil }
        let der = SecCertificateCopyData(leaf) as Data
        return SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }
}

/// URLSessionDelegate that trusts this device's relay and pins LAN relays
/// (see `LocalTLSTrust`).
class LocalhostTrustDelegate: NSObject, URLSessionDelegate {
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        LocalTLSTrust.handle(challenge, completionHandler: completionHandler)
    }
}

/// Centralized service for media loading with proper certificate handling for localhost
class MediaSessionService {
    static let shared = MediaSessionService()

    private let localhostDelegate: LocalhostTrustDelegate
    let session: URLSession

    private init() {
        // Configure session with timeouts suitable for media downloads
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60  // 60 seconds for individual requests
        config.timeoutIntervalForResource = 600  // 10 minutes for full resource
        config.waitsForConnectivity = true
        // Type detection, link previews and cached images: no `.fips` host.
        config.protocolClasses = [FipsHostBlocker.self] + (config.protocolClasses ?? [])

        // Create delegate that trusts self-signed certs for localhost
        self.localhostDelegate = LocalhostTrustDelegate()
        self.session = URLSession(configuration: config, delegate: localhostDelegate, delegateQueue: nil)
    }
}

/// The one URLSession every `WebSocketClient` dials through, and the
/// delegate that hands each socket's callbacks to the client that owns it.
///
/// Each client used to make its own session on every dial. The system keeps
/// a WebSocket task alive after it opened and was cancelled, and the task
/// holds its session, so every dial left a whole session behind even after
/// `invalidateAndCancel()` finished: about 210 an hour in a sim run
/// (memory hunt 2026-12-17; WebSocketClientSessionLeakTests). With one
/// session only the task stays, and nothing is ever invalidated, so the
/// teardown order that once freed a session mid-cleanup (an
/// OS_dispatch_mach_msg use-after-free) no longer exists.
final class WebSocketSessionRouter: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    static let shared = WebSocketSessionRouter()

    /// taskIdentifier -> the client that dialled it, held until the task
    /// completes. Strong on purpose: each client's own session held it as
    /// its delegate the same way, so a client nobody else keeps (a sink's
    /// capture, a fire-and-forget read) still lives while its socket does.
    private var owners: [Int: WebSocketClient] = [:]
    private let lock = NSLock()

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = .infinity
        // Per-client sessions never shared a host limit; many sockets dial
        // the same relay (this device's own relay above all). Defensive:
        // 16 sockets to one host opened under the default limit too (macOS
        // test), but the limit is per session and now every socket shares one.
        config.httpMaximumConnectionsPerHost = 512
        // Serial, like each client's own session was: a socket's open,
        // frames and close reach the client in order.
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    private override init() { super.init() }

    /// A new socket for `client`. Its callbacks go to `client` until it completes.
    func webSocketTask(with request: URLRequest, for client: WebSocketClient) -> URLSessionWebSocketTask {
        lock.lock()
        defer { lock.unlock() }
        let task = session.webSocketTask(with: request)
        owners[task.taskIdentifier] = client
        return task
    }

    /// Sockets whose end hasn't been delivered yet (tests).
    var openTaskCount: Int {
        lock.lock(); defer { lock.unlock() }
        return owners.count
    }

    /// The session every client shares (tests).
    var sessionForTests: URLSession {
        lock.lock(); defer { lock.unlock() }
        return session
    }

    private func owner(of task: URLSessionTask) -> WebSocketClient? {
        lock.lock(); defer { lock.unlock() }
        return owners[task.taskIdentifier]
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        LocalTLSTrust.handle(challenge, completionHandler: completionHandler)
    }

    // Task-level TLS challenge: iOS delivers WebSocket auth challenges here
    // rather than the session-level delegate, so both must be implemented.
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        LocalTLSTrust.handle(challenge, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        owner(of: webSocketTask)?.socketOpened(webSocketTask)
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        owner(of: webSocketTask)?.socketClosed(webSocketTask, closeCode: closeCode, reason: reason)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let client = owners.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        client?.socketCompleted(task, error: error)
    }
}

class WebSocketClient: NSObject, ObservableObject, @unchecked Sendable {
    enum ConnectionState: String {
        case disconnected
        case connecting
        case connected
        case error
    }

    private var webSocketTask: URLSessionWebSocketTask?
    @Published var connectionState: ConnectionState = .disconnected
    private var lastError: String?
    /// The last `.error` was the connect timing out (LookupSocketPool). Main queue.
    private(set) var lastFailureTimedOut = false
    private var isClosing = false
    var isTemporary = false
    /// Every frame, in order, on this socket's own serial `deliveryQueue`,
    /// never the main thread (lane A-L): the feed, thread and lookup sinks
    /// each `receive(on:)` the queue they parse on, so a hop to main first
    /// only made the UI wait behind socket traffic. A sink that touches the
    /// UI must `receive(on: DispatchQueue.main)` itself.
    let messageSubject = PassthroughSubject<String, Never>()
    /// Serial, so frames reach the subscribers in the order they came.
    private let deliveryQueue = DispatchQueue(label: "com.havenapp.websocketclient.deliver", qos: .userInitiated)

    private var url: URL?

    /// NIP-42 for this socket (`answerRelayAuth`): feed, older-page, own
    /// follow-list, fetch and post sockets. DM and Vault sockets sign in on
    /// their own and leave it nil. Set before `connect`.
    private var auth: RelayAuthLink?

    /// Answer the relay's NIP-42 AUTH on this socket (`RelayAuthResponder`):
    /// only for relays in the account's own lists. Call before `connect`.
    func answerRelayAuth() {
        stateQueue.sync {
            guard auth == nil else { return }
            auth = RelayAuthLink { [weak self] text in self?.send(text: text) }
        }
    }

    /// The relay refused `id` with "auth-required:" and this socket is
    /// signing in to send it again: wait for the answer to the resend.
    func awaitsAuthRetry(_ id: String) -> Bool {
        stateQueue.sync { auth }?.awaitsRetry(id) ?? false
    }

    /// A read socket's `CLOSED` for `subId` that is not the end: the relay
    /// refused it until we sign in, and this socket is signing in to send the
    /// REQ again (threads, profiles, hashtags, search…). Callers that treat
    /// CLOSED as EOSE skip it and keep waiting for the resent REQ's answer.
    func closedAwaitsSignIn(_ type: String?, _ subId: String?) -> Bool {
        guard type == "CLOSED", let subId else { return false }
        return takeAuthRefusal(subId)
    }

    /// The caller reads the relay's refusal of `id` (a CLOSED or an OK false)
    /// and asks whether it is the answer. True while this socket signs in to
    /// send it again, or once it was already sent again before the caller got
    /// here (the AUTH's OK is read on the socket queue, ahead of the caller).
    /// Call it once per refusal frame.
    func takeAuthRefusal(_ id: String) -> Bool {
        stateQueue.sync { auth }?.takeRefusal(id) ?? false
    }

    /// A post's timeout holds past 10 s (`RelayAuthState.holdsPublish`).
    func holdsPublishForSignIn(_ id: String) -> Bool {
        stateQueue.sync { auth }?.holdsPublish(id) ?? false
    }

    /// `closedAwaitsSignIn` for a raw frame, for pipelines that parse later:
    /// one prefix check for every frame that isn't a CLOSED.
    func closedAwaitsSignIn(frame text: String) -> Bool {
        guard text.hasPrefix("[\"CLOSED\"") else { return false }
        return closedAwaitsSignIn("CLOSED", RelayAuthState.subId(text, prefix: "[\"CLOSED\","))
    }

    /// A group Create tap: sign in for refused event `id`, asking the signer
    /// app once (`RelayAuthLink.signInForRefused`). True when it started.
    func signInForRefused(_ id: String) -> Bool {
        stateQueue.sync { auth }?.signInForRefused(id) ?? false
    }

    /// Where this socket's sign-in stands (`RelayAuthState.signInProgress`).
    var signInProgress: RelayAuthState.SignInProgress {
        stateQueue.sync { auth }?.signInProgress ?? .none
    }

    /// The caller gave up on event `id`: a later accepted sign-in must not
    /// send it again (RelayAuthLink.forget).
    func forgetAuthRetry(_ id: String) {
        stateQueue.sync { auth }?.forget(id)
    }

    /// The relay accepted this socket's NIP-42 sign-in.
    var relayAuthAccepted: Bool {
        stateQueue.sync { auth }?.isSignedIn ?? false
    }

    /// The account this socket signed in as (or is signing in as), else nil.
    var signedInAccount: String? {
        stateQueue.sync { auth }?.signedAccount
    }

    /// What this socket last told `RelayStatusRecorder`, so each dial is
    /// reported opened, failed, closed or dropped exactly once. Guarded by
    /// `stateQueue`.
    private enum StatusPhase { case idle, dialing, open }
    private var statusPhase = StatusPhase.idle
    private var statusURL = ""
    private var dialStart = Date()

    // Keepalive: send a WebSocket ping every 25 s so iOS doesn't kill idle connections
    // ("Operation timed out" / "Socket is not connected" in the OS log).
    private var pingTimer: DispatchSourceTimer?
    private static let pingInterval: TimeInterval = 25

    /// Serializes ALL access to the mutable connection state above
    /// (`webSocketTask`, `url`, `isClosing`, `pingTimer`, `lastError`).
    /// These properties are touched from many threads — every caller of
    /// connect()/disconnect()/send() (40+ call sites) plus the URLSession
    /// delegate-queue callbacks. Without serialization, concurrent ARC
    /// retain/release on `pingTimer` (a DispatchSourceTimer / OS_dispatch_source)
    /// corrupts its reference count and crashes in libdispatch with
    /// "API MISUSE: Resurrection of an object" (EXC_BREAKPOINT). Every read/write
    /// of the properties above MUST happen on this queue; helpers that assume it
    /// are suffixed `…Locked`.
    private let stateQueue = DispatchQueue(label: "com.havenapp.websocketclient.state")

    deinit {
        // disconnect()'s strong self-capture ensures disconnectLocked() runs
        // before we get here; this covers a client dropped without it.
        // deinit means no other thread holds a strong ref, so no concurrent
        // mutation. The shared session is never invalidated
        // (WebSocketSessionRouter).
        pingTimer?.cancel()
        pingTimer = nil
        statusEndLocked(why: nil)
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
    }

    func connect(url: URL) {
        stateQueue.async { [weak self] in
            guard let self = self else { return }
            self.url = url
            self.disconnectLocked()

            // Never connect: the owner blocked this relay. Reopened by
            // `relayBlocklistChanged` if it is unblocked.
            if RelayBlocklist.isBlocked(url.absoluteString) {
                self.refusedByBlocklist = true
                DispatchQueue.main.async { [weak self] in
                    self?.lastFailureTimedOut = false // refused by the blocklist
                    self?.connectionState = .error
                }
                return
            }

            if !self.isTemporary {
                #if DEBUG
                print("WebSocketClient: Connecting to \(url.absoluteString)")
                #endif
            }

            DispatchQueue.main.async { [weak self] in
                self?.lastFailureTimedOut = false
                self?.connectionState = .connecting
            }
            self.statusURL = url.absoluteString
            self.dialStart = Date()
            self.statusPhase = .dialing
            RelayStatusRecorder.shared.dialing(self.statusURL)
            // A fresh NIP-42 state per socket, from the dial: frames sent
            // before the handshake ride this socket too.
            self.auth?.newSocket(url: self.statusURL)

            var request = URLRequest(url: url)
            request.setValue(RelayUserAgent.value, forHTTPHeaderField: "User-Agent")

            let task = WebSocketSessionRouter.shared.webSocketTask(with: request, for: self)
            self.webSocketTask = task
            task.resume()

            self.startPingTimerLocked()
            self.receiveMessagesLocked()
        }
    }

    /// Refused at connect because the relay was blocked. Guarded by `stateQueue`.
    private var refusedByBlocklist = false

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(relayBlocklistChanged),
                                               name: RelayBlocklist.changed, object: nil)
    }

    /// Blocking a relay drops a socket already open to it; unblocking reopens
    /// one that was refused.
    @objc private func relayBlocklistChanged() {
        stateQueue.async { [weak self] in
            guard let self, let url = self.url else { return }
            let blocked = RelayBlocklist.isBlocked(url.absoluteString)
            if blocked, self.webSocketTask != nil {
                self.disconnectLocked()
                self.refusedByBlocklist = true
                DispatchQueue.main.async { [weak self] in
                    self?.lastFailureTimedOut = false // refused by the blocklist
                    self?.connectionState = .error
                }
            } else if !blocked, self.refusedByBlocklist {
                self.refusedByBlocklist = false
                self.connect(url: url)
            }
        }
    }

    func disconnect() {
        // Strong capture: keeps the client alive until disconnectLocked()
        // actually runs and tears down the timer + session on stateQueue.
        // Without this, callers that drop their reference right after
        // disconnect() (NostrService.resetConnections / handleAccountSwitch)
        // can trigger deinit before the async block executes — the deinit
        // then tears down dispatch/URLSession objects outside stateQueue
        // serialization, racing with the session's internal mach-port
        // cleanup and causing an OS_dispatch_mach_msg use-after-free.
        stateQueue.async {
            self.refusedByBlocklist = false
            self.disconnectLocked()
        }
    }

    /// Tears down the active socket and ping timer. MUST run on `stateQueue`.
    private func disconnectLocked() {
        isClosing = true
        statusEndLocked(why: nil)
        auth?.closed()
        stopPingTimerLocked()
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        DispatchQueue.main.async { [weak self] in
            self?.connectionState = .disconnected
        }
        isClosing = false
    }

    func send(text: String) {
        stateQueue.async { [weak self] in
            guard let self = self, let task = self.webSocketTask else { return }
            // Before the send: the relay's CLOSED / OK for it can't come first.
            self.auth?.sent(text)
            task.send(.string(text)) { error in
                if let error = error {
                    #if DEBUG
                    print("WebSocketClient: Send error: \(error.localizedDescription)")
                    #endif
                }
            }
        }
    }

    /// Tells `RelayStatusRecorder` how the current dial ended: a dial that
    /// never opened failed (or was dropped, `why` nil, by our own close), an
    /// open socket closed. Once per dial. MUST run on `stateQueue`.
    private func statusEndLocked(why: String?) {
        switch statusPhase {
        case .idle: return
        case .dialing:
            if let why { RelayStatusRecorder.shared.failed(statusURL, why: why) }
            else { RelayStatusRecorder.shared.dialDropped(statusURL) }
        case .open:
            RelayStatusRecorder.shared.closed(statusURL, why: why)
        }
        statusPhase = .idle
    }

    // MARK: - Liveness

    /// Asks the socket whether it is still there, with a WebSocket ping, and
    /// reports whether it answered before `timeout`.
    ///
    /// `connectionState` is not an answer to that question: a socket the system
    /// killed while the app was suspended still reads `.connected` until the
    /// next keepalive ping notices (up to `pingInterval`). Callers that would
    /// otherwise reconnect blindly — and so pay a fresh relay AUTH signature
    /// through the remote signer — ask this first.
    func probeAlive(timeout: TimeInterval = 3, completion: @escaping (Bool) -> Void) {
        let queue = stateQueue
        queue.async { [weak self] in
            guard let self = self, let task = self.webSocketTask, !self.isClosing else {
                completion(false)
                return
            }
            // `answered` and both closures below run only on `queue`, so the
            // first answer wins without a lock and `completion` runs once.
            var answered = false
            let finish: (Bool) -> Void = { alive in
                guard !answered else { return }
                answered = true
                completion(alive)
            }
            // Deliberately captures `queue`, not `self`: if the client is
            // released while the ping is out, the caller still gets an answer.
            task.sendPing { error in queue.async { finish(error == nil) } }
            queue.asyncAfter(deadline: .now() + timeout) { finish(false) }
        }
    }

    // MARK: - Keepalive Ping

    /// MUST run on `stateQueue`.
    private func startPingTimerLocked() {
        stopPingTimerLocked()
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + Self.pingInterval, repeating: Self.pingInterval)
        timer.setEventHandler { [weak self] in
            guard let self = self else { return }
            // Read the socket on the state queue so we never race `webSocketTask`.
            self.stateQueue.async { [weak self] in
                guard let self = self, let task = self.webSocketTask else { return }
                task.sendPing { [weak self] error in
                    if let error = error {
                        self?.stateQueue.async { [weak self] in
                            // Only if this ping was for the socket still in use.
                            guard let self, self.webSocketTask === task else { return }
                            self.stopPingTimerLocked()
                            self.statusEndLocked(why: "No answer to ping")
                        }
                        #if DEBUG
                        print("WebSocketClient: Ping failed (\(error.localizedDescription)) — marking error")
                        #endif
                        DispatchQueue.main.async { [weak self] in
                            self?.connectionState = .error
                        }
                    }
                }
            }
        }
        timer.resume()
        pingTimer = timer
    }

    /// MUST run on `stateQueue`.
    private func stopPingTimerLocked() {
        pingTimer?.cancel()
        pingTimer = nil
    }

    // MARK: - Message Receiving

    /// MUST run on `stateQueue` (reads `webSocketTask`).
    private func receiveMessagesLocked() {
        guard let task = webSocketTask else { return }
        let relay = statusURL
        let auth = self.auth
        task.receive { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let message):
                switch message {
                case .string(let text):
                    #if DEBUG
                    if !self.isTemporary && self.shouldLogReceive() {
                        print("WebSocketClient: Received: \(text.prefix(80))")
                    }
                    #endif
                    RelayStatusRecorder.shared.frame(relay, text)
                    // Before the subscribers: a post's sink asks awaitsAuthRetry.
                    auth?.receive(text)
                    // One serial queue per socket, off main (messageSubject).
                    self.deliveryQueue.async { [weak self] in
                        self?.messageSubject.send(text)
                    }
                case .data(let data):
                    if let text = String(data: data, encoding: .utf8) {
                        RelayStatusRecorder.shared.frame(relay, text)
                        auth?.receive(text)
                        self.deliveryQueue.async { [weak self] in
                            self?.messageSubject.send(text)
                        }
                    }
                @unknown default:
                    break
                }
                // Continue receiving — hop back onto stateQueue to read `webSocketTask` safely.
                self.stateQueue.async { [weak self] in
                    guard let self, self.webSocketTask === task else { return }
                    self.receiveMessagesLocked()
                }
            case .failure(let error):
                self.stateQueue.async { [weak self] in
                    // A replaced socket's receive fails when it is cancelled;
                    // that is not news about the socket in use.
                    guard let self = self, !self.isClosing, self.webSocketTask === task else { return }
                    // The socket is dead: its keepalive would only keep
                    // re-marking it as failed every 25 s. Whoever owns the
                    // client reconnects with a new socket and a new timer.
                    self.stopPingTimerLocked()
                    self.statusEndLocked(why: RelayFailReason.text(response: task.response, error: error))
                    #if DEBUG
                    if self.shouldLogClosed() {
                        print("WebSocketClient: Receive error: \(error.localizedDescription)")
                    }
                    #endif
                    DispatchQueue.main.async { [weak self] in
                        self?.lastFailureTimedOut = (error as NSError).code == NSURLErrorTimedOut
                        self?.connectionState = .error
                        self?.lastError = error.localizedDescription
                    }
                }
            }
        }
    }

    // Throttle logging to avoid excessive debug output
    private var lastReceiveLog: Date = .distantPast
    private func shouldLogReceive() -> Bool {
        let now = Date()
        if now.timeIntervalSince(lastReceiveLog) > 2.0 {
            lastReceiveLog = now
            return true
        }
        return false
    }

    private var lastClosedLog: Date = .distantPast
    private func shouldLogClosed() -> Bool {
        let now = Date()
        if now.timeIntervalSince(lastClosedLog) > 5.0 {
            lastClosedLog = now
            return true
        }
        return false
    }

    // MARK: - Socket events (from WebSocketSessionRouter)

    fileprivate func socketOpened(_ webSocketTask: URLSessionWebSocketTask) {
        stateQueue.async { [weak self] in
            guard let self = self, self.webSocketTask === webSocketTask else { return }
            if self.statusPhase == .dialing {
                self.statusPhase = .open
                RelayStatusRecorder.shared.opened(self.statusURL, handshakeMs: Int(Date().timeIntervalSince(self.dialStart) * 1000))
            }
            #if DEBUG
            if !self.isTemporary {
                print("WebSocketClient: Connected to \(self.url?.absoluteString ?? "unknown")")
            }
            #endif
            DispatchQueue.main.async { [weak self] in
                self?.connectionState = .connected
            }
        }
    }

    fileprivate func socketClosed(_ webSocketTask: URLSessionWebSocketTask, closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        stateQueue.async { [weak self] in
            // Only the socket in use. `connect` replaces the socket and the
            // old one's close (1001, our own `goingAway`) arrives after the
            // new one is up: reported, it flipped the new socket to
            // `.disconnected` then `.error` and stopped its keepalive, and
            // owners that count `.error` as a relay failure reconnected
            // (sweep 2026-11-01; WebSocketClientStaleCloseTests).
            guard let self = self, self.webSocketTask === webSocketTask else { return }
            self.stopPingTimerLocked()
            guard !self.isClosing else { return }
            let words = reason.flatMap { String(data: $0, encoding: .utf8) }.flatMap { $0.isEmpty ? nil : $0 }
            self.statusEndLocked(why: words.map { "Closed by the relay: \($0)" } ?? "Closed by the relay (\(closeCode.rawValue))")
            #if DEBUG
            if self.shouldLogClosed() {
                print("WebSocketClient: Closed with code \(closeCode)")
            }
            #endif
            DispatchQueue.main.async { [weak self] in
                self?.connectionState = .disconnected
            }
        }
    }

    fileprivate func socketCompleted(_ task: URLSessionTask, error: Error?) {
        stateQueue.async { [weak self] in
            // As for didClose: a replaced socket ends with "cancelled".
            guard let self = self, self.webSocketTask === task else { return }
            self.stopPingTimerLocked()
            guard let error = error else {
                self.statusEndLocked(why: nil)
                return
            }
            self.statusEndLocked(why: RelayFailReason.text(response: task.response, error: error))
            #if DEBUG
            if self.shouldLogClosed() {
                print("WebSocketClient: Completed with error: \(error.localizedDescription)")
            }
            #endif
            DispatchQueue.main.async { [weak self] in
                self?.lastFailureTimedOut = (error as NSError).code == NSURLErrorTimedOut
                self?.connectionState = .error
                self?.lastError = error.localizedDescription
            }
        }
    }
}

// MARK: - TLS Trust Bypass for Local Relay

/// A URLSession for the local relay, which uses a self-signed certificate.
/// Trust follows `LocalTLSTrust`.
class TLSSkipSession: NSObject, URLSessionDelegate {
    static let shared: URLSession = {
        let delegate = TLSSkipSession()
        let configuration = URLSessionConfiguration.default
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }()

    nonisolated func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        LocalTLSTrust.handle(challenge, completionHandler: completionHandler)
    }
}

/// The User-Agent every relay connection sends: "NostrVault/<version> (iOS|macOS)".
/// Relay operators see which app is connecting. Not used for the nostr.build
/// GIF, link-preview or video requests, which keep their own agents.
enum RelayUserAgent {
    static var value: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        #if os(iOS)
        let platform = "iOS"
        #else
        let platform = "macOS"
        #endif
        return "NostrVault/\(version) (\(platform))"
    }
}
