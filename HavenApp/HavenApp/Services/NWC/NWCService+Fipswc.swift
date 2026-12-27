import Foundation
import Combine
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// FIPSWC: wallet connect to Zeus over the FIPS mesh (PLANS/FIPSWC_SPEC_2026_12_18.md
/// §2.1, §2.7). A `nostr+fipswc://` link goes through FIPS Node's `stream`
/// (`FipswcRoute`), never a relay, and nothing is signed with the account
/// key: the 23194 is signed with the link's own secret, as for relay NWC.
extension NWCService.NWCConnectionData {
    var isFips: Bool { fips != nil }

    /// NIP-44 to a FIPSWC door (it refuses NIP-04); NIP-04 to a relay wallet, as before.
    func encrypt(_ plaintext: String) throws -> String {
        if isFips {
            return try NIP44Service.encrypt(plaintext: plaintext, recipientPubkey: pubkey, senderPrivkey: secret)
        }
        return try NIP04Service.encrypt(plaintext: plaintext, remotePubkey: pubkey, localPrivkey: secret)
    }

    func decrypt(_ ciphertext: String) throws -> String {
        if isFips {
            return try NIP44Service.decrypt(ciphertext: ciphertext, senderPubkey: pubkey, recipientPrivkey: secret)
        }
        return try NIP04Service.decrypt(ciphertext: ciphertext, remotePubkey: pubkey, localPrivkey: secret)
    }

    /// The 23194's tags: the wallet, plus `encryption nip44_v2` for FIPSWC.
    var requestTags: [[String]] {
        isFips ? FipswcWire.requestTags(wallet: pubkey) : [["p", pubkey]]
    }

    /// The reply sub. A relay gets `#e` (as before); the door needs `#p`
    /// (it refuses `#e` alone) and the reply is matched by its `e` tag after.
    func replyFilter(requestId: String, client: String) -> [String: Any] {
        isFips ? FipswcWire.replyFilter(wallet: pubkey, client: client)
               : ["kinds": [23195], "authors": [pubkey], "#e": [requestId]]
    }

    /// The socket to dial: the wallet's relay, or for FIPSWC the loopback
    /// stream proxy. A FIPSWC failure throws its §2.7 state; it never falls
    /// back to a relay.
    func socketURL() async throws -> URL {
        if let fips {
            return try await NWCService.fipswcSocketURL(fips)
        }
        guard let relayURL else { throw NWCService.NWCError.invalidURI }
        return relayURL
    }

    /// For logs: the relay host, or "FIPS mesh". Never the loopback token.
    var logHost: String { isFips ? "FIPS mesh" : (relayURL?.host ?? "relay") }

    /// How long to wait for an answer: FIPSWC gives a frozen Zeus
    /// `FipswcState.answerWait`, then says to open it.
    func answerWait(_ timeout: TimeInterval) -> TimeInterval {
        isFips ? min(timeout, FipswcState.answerWait) : timeout
    }

    /// The error for "no answer in time": `zeusAsleep` for FIPSWC.
    func noAnswerError() -> Error {
        guard isFips else { return NWCService.NWCError.timedOut }
        let f = FipswcFailure(state: .zeusAsleep)
        Task { @MainActor in FipswcStatus.shared.show(f.state) }
        return f
    }

    /// The socket never came up. FIPSWC: the stream to Zeus's node didn't
    /// carry (far node gone, or the node refused the token).
    func notConnectedError() -> Error {
        guard isFips else { return NWCService.NWCError.notConnected }
        let f = FipswcFailure(state: .unreachable(lastReached: FipswcStatus.lastReached))
        Task { @MainActor in FipswcStatus.shared.show(f.state) }
        return f
    }

    /// A door frame that ends the request (`OK false`, `CLOSED`), as an error;
    /// nil for any other frame, and always nil for a relay wallet.
    func doorRefusal(_ frame: [Any], requestId: String, subId: String) -> Error? {
        guard isFips, case .refused(let reason) = FipswcWire.classify(frame, requestId: requestId, subId: subId)
        else { return nil }
        let f = FipswcWire.failure(forRefusal: reason)
        RelayProcessManager.shared.addLog("NWC: FIPSWC door refused the request (\(f.state.text()))", level: "ERROR")
        Task { @MainActor in FipswcStatus.shared.show(f.state) }
        return f
    }

    /// The reply came: the door is there. A NIP-47 `UNAUTHORIZED` means Zeus
    /// turned this connection off.
    func answered(errorCode: String? = nil) {
        guard isFips else { return }
        let s = errorCode.flatMap { FipswcState.state(forDoorRefusal: $0) } ?? .ready
        Task { @MainActor in FipswcStatus.shared.show(s) }
    }
}

extension NWCService {
    /// One route for the app, on the real UDP bridge.
    nonisolated static let fipswcRoute = FipswcRoute(log: { RelayProcessManager.shared.addLog($0, level: "INFO") }) { link in
        let installed = FipswcStatus.installedHint
        let out = FipswcState.reach(ask: FipsNodeBridgeClient.ask, link: link, installed: installed,
                                    lastReached: FipswcStatus.lastReached)
        if out.0 == .ready { FipswcStatus.lastReached = Date() }
        return out
    }

    /// Call right after the saved wallet link changed from `old` to `new`
    /// (connect, disconnect, app reset). The link is the device's, shared by
    /// all its accounts, so removing one account doesn't come here.
    static func walletLinkSaved(old: String, new: String) {
        guard linkTurn.saved(old: old, new: new), let gone = FipswcLink.parse(old) else { return }
        fipswcRoute.release(gone)
    }

    /// Around the connect test of a pasted link. Call `connectTestEnded` after
    /// a link that answered was saved: any other closes the port it opened.
    static func connectTestBegan(_ uri: String) {
        if let link = FipswcLink.parse(uri) { fipswcRoute.testBegan(link) }
    }

    static func connectTestEnded(_ uri: String) {
        guard let link = FipswcLink.parse(uri) else { return }
        fipswcRoute.testEnded(link, saved: FipswcLink.parse(ConfigService.shared.config.nwcURI))
    }

    nonisolated static func fipswcSocketURL(_ link: FipswcLink) async throws -> URL {
        await MainActor.run { FipswcStatus.shared.refreshInstalled() }
        do {
            let url = try await Task.detached(priority: .userInitiated) {
                try fipswcRoute.socketURL(for: link) { s in Task { @MainActor in FipswcStatus.shared.show(s) } }
            }.value
            RelayProcessManager.shared.addLog("NWC: Zeus reached through FIPS Node (no relay)", level: "INFO")
            return url
        } catch {
            RelayProcessManager.shared.addLog("NWC: FIPSWC \(error.localizedDescription)", level: "ERROR")
            throw error
        }
    }
}

/// What the wallet card shows for a FIPSWC wallet (§2.7), and its button.
@MainActor
final class FipswcStatus: ObservableObject {
    static let shared = FipswcStatus()

    @Published private(set) var state: FipswcState = .connecting

    /// Last answer of `fipsnode://` opening, for the off-main reach.
    nonisolated(unsafe) static var installedHint = true

    /// When Zeus's node last answered a `stream` ("Last reached 12:04").
    /// Its own key: the signer's (`FipsNodeBridgeClient.lastReached`) says nothing about Zeus.
    nonisolated static var lastReached: Date? {
        get { UserDefaults.standard.object(forKey: "fipswc.lastReached") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "fipswc.lastReached") }
    }

    private var observer: NSObjectProtocol?
    /// The one pending timer retry while Zeus's node can't be reached.
    private var retryTask: Task<Void, Never>?
    private var attempt = 0

    private init() {
        #if canImport(UIKit)
        let active = UIApplication.didBecomeActiveNotification
        #else
        let active = NSApplication.didBecomeActiveNotification
        #endif
        observer = NotificationCenter.default.addObserver(forName: active, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { FipswcStatus.shared.cameBack() }
        }
    }

    func show(_ s: FipswcState) {
        state = s
        guard s.retriesOnTimer else {
            if s == .ready { attempt = 0 }
            if s != .connecting { retryTask?.cancel(); retryTask = nil }
            return
        }
        // Far node gone: back off 2, 4 … 60 s, one timer at a time.
        guard retryTask == nil else { return }
        attempt += 1
        let wait = FipsSignerStateLogic.backoff(attempt: attempt)
        retryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.retryTask = nil
            guard self.state.retriesOnTimer, Self.isFrontmost else { return }
            await self.check()
        }
    }

    private static var isFrontmost: Bool {
        #if canImport(UIKit)
        return UIApplication.shared.applicationState == .active
        #else
        return NSApplication.shared.isActive
        #endif
    }

    func refreshInstalled() { Self.installedHint = FipsNodeBridgeClient.fipsNodeInstalled }

    /// The button on the card.
    func act() {
        switch state.action {
        case .none, .pairAgain: return
        case .installFipsNode: PlatformURL.open(FipsSignerPill.fipsNodePage)
        case .openFipsNode: if let u = URL(string: "fipsnode://") { PlatformURL.open(u) }
        case .openZeus: ZeusWake.shared.openZeus(fips: true)
        case .retry: Task { await check() }
        }
    }

    /// One `get_balance` to see where Zeus stands now; the state follows.
    func check() async {
        let uri = ConfigService.shared.config.nwcURI
        guard FipswcLink.names(uri) else { return }
        state = .connecting
        do {
            _ = try await NWCService.getBalance(uri: uri)
            show(.ready)
        } catch let f as FipswcFailure {
            show(f.state)
        } catch let e as NSError where e.domain == "NWC" {
            // Zeus answered with a NIP-47 error: it is there, unless it said UNAUTHORIZED.
            show((e.userInfo["code"] as? String).flatMap(FipswcState.state(forDoorRefusal:)) ?? .ready)
        } catch {
            show(.unreachable(lastReached: Self.lastReached))
        }
    }

    /// Back in the app (from Zeus or FIPS Node): look again when the state says so.
    private func cameBack() {
        guard FipswcLink.names(ConfigService.shared.config.nwcURI), state.retriesOnForeground else { return }
        Task { await check() }
    }
}
