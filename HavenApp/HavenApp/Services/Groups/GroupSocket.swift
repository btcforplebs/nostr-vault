import Foundation
import Combine

/// One connection to one group relay, shared by every group on it. Opens at
/// launch (not when a screen opens: the October Apple bug), keeps each
/// group's REQs and sends them again on every reconnect, and comes back by
/// itself with backoff. NIP-42 is the shared `RelayAuthResponder`
/// (`answerRelayAuth`): REQs go out at once and a relay that refuses one
/// with `auth-required:` gets it again after sign-in. No fixed timer.
///
/// Frames come out signature-checked, on the main actor, via `onFrame`.
@MainActor
final class GroupSocket {
    enum Frame {
        case event(GroupWireEvent, subscription: String)
        case eose(subscription: String)
        case answer(GroupFrames.Answer)
    }

    let url: String
    var onFrame: ((Frame) -> Void)?
    var onState: ((WebSocketClient.ConnectionState) -> Void)?
    /// The relay's NIP-11 key arrived (or the relay named none).
    var onRelayKey: ((GroupRouting.RelayKey) -> Void)?
    /// The relay's own key (NIP-11 `pubkey`): only it may sign the group's
    /// 39000-39002 (`GroupRouting.verdict`). Asked once per connection
    /// until known; a network failure leaves it unknown for the next one.
    private(set) var relayKey = GroupRouting.RelayKey.unknown
    private var relayKeyTask: Task<Void, Never>?

    private(set) var client: WebSocketClient
    private var cancellables = Set<AnyCancellable>()
    /// Subscription id → its REQ frame, re-sent on every (re)connect.
    private var subscriptions: [String: String] = [:]
    /// EVENT frames written while the socket was not open; sent on connect.
    private var outbox: [String] = []
    private var attempt = 0
    private var reconnectTask: Task<Void, Never>?
    private var closed = false
    /// This dial got as far as connecting: a later disconnect is a real drop,
    /// not the reset `connect` does first.
    private var dialStarted = false
    /// This connection's REQs went out again after its sign-in was accepted.
    private var resentAfterSignIn = false
    private static let parseQueue = DispatchQueue(label: "nv.groups.parse", qos: .userInitiated)

    var isConnected: Bool { client.connectionState == .connected }

    init(url: String) {
        self.url = url
        client = WebSocketClient()
    }

    /// Dials now if the socket is down, cutting short a backoff wait (back
    /// in front, or the user acted): no waiting up to a minute.
    func open() {
        closed = false
        guard client.connectionState == .disconnected || client.connectionState == .error,
              let target = URL(string: url) else { return }
        reconnectTask?.cancel()
        reconnectTask = nil
        dial(target)
    }

    func close() {
        closed = true
        relayKeyTask?.cancel()
        relayKeyTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        cancellables.removeAll()
        client.disconnect()
        outbox.removeAll()
    }

    /// Keeps `filters` open under `id`, now and after every reconnect.
    func subscribe(_ id: String, filters: [[String: Any]]) {
        guard let frame = Self.frame(["REQ", id] + filters) else { return }
        subscriptions[id] = frame
        if isConnected { client.send(text: frame) }
    }

    func unsubscribe(_ id: String) {
        guard subscriptions.removeValue(forKey: id) != nil else { return }
        if isConnected, let frame = Self.frame(["CLOSE", id]) { client.send(text: frame) }
    }

    var hasSubscriptions: Bool { !subscriptions.isEmpty }

    /// A REQ sent once, now or when the socket opens, and never again on a
    /// reconnect or after sign-in (the shared sign-in link still resends it
    /// once if the relay refused it with `auth-required:`). For a REQ whose
    /// every send makes something new: pyramid mints an invite code per
    /// 28935 REQ (`GroupService+RelayInvite`).
    func requestOnce(_ id: String, filters: [[String: Any]]) {
        guard !closed, let frame = Self.frame(["REQ", id] + filters) else { return }
        if isConnected { client.send(text: frame) } else { outbox.append(frame); open() }
    }

    /// Ends a `requestOnce`.
    func endRequest(_ id: String) {
        if isConnected, let frame = Self.frame(["CLOSE", id]) { client.send(text: frame) }
    }

    /// Sends an EVENT frame now, or when the socket opens. False when the
    /// socket is closed for good (the caller fails the send at once).
    @discardableResult
    func publish(_ frame: String) -> Bool {
        guard !closed else { return false }
        if isConnected { client.send(text: frame) } else { outbox.append(frame); open() }
        return true
    }

    /// Takes back event `id`, whose send, join or leave has failed: out of
    /// the outbox (not sent yet) and out of the sign-in resend list (refused
    /// with `auth-required:`), so it can't go out later behind the user's back.
    func withdraw(_ frame: String, id: String) {
        outbox.removeAll { $0 == frame }
        client.forgetAuthRetry(id)
    }

    /// The relay refused `id` with `auth-required:` and this socket is signing in to send it again.
    func awaitsAuthRetry(_ id: String) -> Bool { client.awaitsAuthRetry(id) }

    /// A Create tap: sign in for refused `id`, asking the signer app once.
    func signInForRefused(_ id: String) -> Bool { client.signInForRefused(id) }

    var signInProgress: RelayAuthState.SignInProgress { client.signInProgress }

    // MARK: - Connection

    private func dial(_ target: URL) {
        cancellables.removeAll()
        dialStarted = false
        resentAfterSignIn = false
        // The old client's session would otherwise stay alive (an `.error`
        // dial never invalidates it): one leaked session per failed retry.
        self.client.disconnect()
        let client = WebSocketClient()
        self.client = client
        client.answerRelayAuth()
        client.messageSubject
            .receive(on: Self.parseQueue)
            .compactMap(Self.parse)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] frame in
                self?.resendAfterSignIn(frame)
                self?.onFrame?(frame)
            }
            .store(in: &cancellables)
        client.$connectionState
            .dropFirst()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in self?.stateChanged(state) }
            .store(in: &cancellables)
        client.connect(url: target)
    }

    private func stateChanged(_ state: WebSocketClient.ConnectionState) {
        onState?(state)
        switch state {
        case .connected:
            dialStarted = true
            attempt = 0
            for frame in subscriptions.values { client.send(text: frame) }
            let waiting = outbox
            outbox.removeAll()
            for frame in waiting { client.send(text: frame) }
            fetchRelayKey()
        case .disconnected, .error:
            if dialStarted || state == .error { scheduleReconnect() }
        case .connecting:
            dialStarted = true
        }
    }

    private func scheduleReconnect() {
        guard !closed, reconnectTask == nil, let target = URL(string: url) else { return }
        let delay = min(pow(2, Double(min(attempt, 6))), 60)
        attempt += 1
        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled, !self.closed else { return }
            self.reconnectTask = nil
            guard !self.isConnected, self.client.connectionState != .connecting else { return }
            self.dial(target)
        }
    }

    /// A relay may answer a REQ made before sign-in with less, and no
    /// CLOSED: relay29 and pyramid leave a private group's admins and members
    /// (39001/39002) out for a reader they don't know yet. So once the relay
    /// accepts this connection's AUTH, every REQ goes out again, once (same
    /// ids, so each replaces itself; the timeline drops repeats).
    private func resendAfterSignIn(_ frame: Frame) {
        guard !resentAfterSignIn, case .answer(.ok(_, true, _)) = frame, client.relayAuthAccepted else { return }
        resentAfterSignIn = true
        for frame in subscriptions.values { client.send(text: frame) }
    }

    // MARK: - Relay key

    private func fetchRelayKey() {
        // On Never Connect: not even its info page is asked for.
        guard relayKey == .unknown, relayKeyTask == nil, !RelayBlocklist.isBlocked(url),
              let ws = URL(string: url), let info = RelayInfoDocument.url(forRelay: ws) else { return }
        relayKeyTask = Task { @MainActor [weak self] in
            var req = URLRequest(url: info, timeoutInterval: 8)
            req.setValue("application/nostr+json", forHTTPHeaderField: "Accept")
            // At most 64 KB, and 8 s for the whole answer (a drip can't hold it open).
            let answer = await CappedBody.fetch(req, seconds: 8)
            guard let self, !Task.isCancelled, !self.closed else { return }
            self.relayKeyTask = nil
            // No answer at all (or one too big): ask again on the next connection.
            guard let (data, http) = answer else { return }
            switch http.statusCode {
            case 200..<300:
                self.relayKey = GroupRouting.relayKey(fromInfo: data)
                if let info = RelayPageInfo(document: data) { RelayPageStore.shared.remember(info, for: self.url) }
            case 400..<500: self.relayKey = .none
            default: return
            }
            self.onRelayKey?(self.relayKey)
        }
    }

    // MARK: - Frames

    /// EVENT (signature checked), EOSE, OK and CLOSED; anything else is nil.
    nonisolated static func parse(_ text: String) -> Frame? {
        guard let frame = RelayFrame.parse(text) else { return nil }
        switch frame.type {
        case "EVENT":
            guard frame.json.count >= 3, let sub = frame.json[1] as? String,
                  let dict = frame.json[2] as? [String: Any],
                  NostrEventVerifier.isValid(dict),
                  let event = GroupWireEvent(json: dict) else { return nil }
            return .event(event, subscription: sub)
        case "EOSE":
            guard frame.json.count >= 2, let sub = frame.json[1] as? String else { return nil }
            return .eose(subscription: sub)
        default:
            return GroupFrames.answer(frame.json).map(Frame.answer)
        }
    }

    nonisolated static func frame(_ value: [Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes]) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
