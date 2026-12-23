import Combine
import Foundation

/// Scan Relays: asks the vault and the account's read relays for every
/// follow list of one account they still hold. It only reads.
@MainActor
final class FollowListScan: ObservableObject {
    /// What was found, newest first, one per list.
    @Published private(set) var found: [ListVersion] = []
    @Published private(set) var running = false
    @Published private(set) var finished = false
    private(set) var asked = 0
    private(set) var answered = 0
    /// Whose lists `found` holds.
    private(set) var pubkey = ""

    private static let timeout: TimeInterval = 15
    private var clients: [WebSocketClient] = []
    private var subs = Set<AnyCancellable>()
    /// This scan, so a stopped one's timer can't end the next.
    private var run = UUID()

    func start(pubkey: String) {
        reset()
        guard !pubkey.isEmpty else { return }
        self.pubkey = pubkey
        let relay = RelayProcessManager.shared, config = ConfigService.shared.config
        let own = relay.isRunning && !relay.isBooting ? [config.nostrURL] : []
        let urls = (own + config.readRelays).compactMap { URL(string: $0) }
        asked = urls.count
        guard !urls.isEmpty else { finished = true; return }
        running = true
        let current = run
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.timeout) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.run == current else { return }
                self.finish()
            }
        }
        for url in urls { ask(url, for: pubkey) }
    }

    /// Stops asking; what was found stays.
    func stop() {
        if running { finish() }
    }

    func reset() {
        close()
        found = []
        finished = false
        pubkey = ""
        asked = 0
        answered = 0
    }

    private func ask(_ url: URL, for pubkey: String) {
        let client = WebSocketClient()
        client.isTemporary = true
        clients.append(client)
        var done = false
        client.messageSubject
            .receive(on: DispatchQueue.main)
            .sink { [weak self] text in
                guard let self, self.running, !done, let data = text.data(using: .utf8),
                      let message = try? JSONSerialization.jsonObject(with: data) as? [Any],
                      let type = message.first as? String else { return }
                if type == "EVENT", message.count >= 3, let event = message[2] as? [String: Any] {
                    self.take(event)
                } else if type == "EOSE" {
                    done = true
                    self.answered += 1
                    if self.answered >= self.asked { self.finish() }
                }
            }
            .store(in: &subs)
        client.$connectionState
            .receive(on: DispatchQueue.main)
            .sink { [weak client] state in
                guard state == .connected else { return }
                // No limit: every version the relay still has.
                let ask: [Any] = ["REQ", "k3-recovery-\(UUID().uuidString.prefix(4))", ["kinds": [3], "authors": [pubkey]]]
                guard let data = try? JSONSerialization.data(withJSONObject: ask),
                      let text = String(data: data, encoding: .utf8) else { return }
                client?.send(text: text)
            }
            .store(in: &subs)
        client.connect(url: url)
    }

    /// A relay can send anything, and Restore signs this list as yours: only
    /// the account's own, validly signed list counts. The signature is
    /// checked last, once per list.
    private func take(_ event: [String: Any]) {
        guard let version = FollowListCopies.version(event: event, pubkey: pubkey),
              !found.contains(where: { $0.id == version.id }),
              NostrEventVerifier.isValid(event) else { return }
        found = (found + [version]).sorted(by: ListHistory.newerFirst)
    }

    private func finish() {
        close()
        finished = true
    }

    private func close() {
        run = UUID()
        running = false
        clients.forEach { $0.disconnect() }
        clients = []
        subs.removeAll()
    }
}
