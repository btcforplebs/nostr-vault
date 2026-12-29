import Combine
import Foundation

/// Notes arriving, as they arrive: it listens in on the connections the feed
/// already has open and counts each relay's EVENTs. It opens no connection
/// and asks for nothing, so with the feed's connections down it hears nothing
/// and the river's notes stop.
@MainActor
final class RiverTraffic {
    /// Counts from the sockets' own queues until the next frame takes them.
    private final class Tally: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [String: Int] = [:]

        /// True when it was empty: someone should come and look.
        func add(_ relay: String) -> Bool {
            lock.lock(); defer { lock.unlock() }
            let first = counts.isEmpty
            counts[relay, default: 0] += 1
            return first
        }

        func take() -> [String: Int] {
            lock.lock(); defer { lock.unlock() }
            defer { counts = [:] }
            return counts
        }
    }

    private let tally = Tally()
    private var listening: [ObjectIdentifier: AnyCancellable] = [:]
    /// Notes came in after a quiet spell.
    var onArrival: () -> Void = {}

    /// Follows the feed's connections as they come and go.
    func listen(to clients: [String: WebSocketClient]) {
        var next: [ObjectIdentifier: AnyCancellable] = [:]
        for (url, client) in clients {
            // The feed's own paging sockets go by "page-…", not an address.
            guard url.hasPrefix("ws") else { continue }
            let id = ObjectIdentifier(client)
            if let kept = listening[id] { next[id] = kept; continue }
            let relay = RiverMap.key(url), tally = tally
            // The sockets send off main; only the count crosses over.
            next[id] = client.messageSubject.sink { [weak self] message in
                guard message.hasPrefix("[\"EVENT\""), tally.add(relay) else { return }
                DispatchQueue.main.async { self?.onArrival() }
            }
        }
        listening = next
    }

    func stop() {
        listening = [:]
        _ = tally.take()
    }

    /// What arrived since last asked, by relay.
    func take() -> [String: Int] { tally.take() }
}
