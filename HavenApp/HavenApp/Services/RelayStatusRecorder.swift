import Foundation
import Combine

/// The app's one `RelayStatusBook` (Relays page plan A-O8): every relay
/// socket reports here through `WebSocketClient` (dial, open, close,
/// failure, and the NOTICE / CLOSED / OK-false / AUTH frames it reads), the
/// DM read and the Vault report their sign-in results, and `RelayProbe` its
/// speed checks. The Relays page (A-O10) watches `statuses`. Memory only,
/// for this app run. Twin of Android's `service/RelayStatusRecorder.kt`.
///
/// Callable from any thread: the book is behind a lock, and `statuses` is
/// published on the main queue at most every `publishEvery`, since a feed
/// load touches dozens of relays at once.
final class RelayStatusRecorder: ObservableObject, @unchecked Sendable {
    static let shared = RelayStatusRecorder()

    static let publishEvery: TimeInterval = 0.25

    /// Keyed by `RelayStatusBook.key`. Main queue.
    @Published private(set) var statuses: [String: RelayStatusBook.RelayStatus] = [:]

    private let lock = NSLock()
    private var book = RelayStatusBook()
    private var publishQueued = false

    /// The newest status of `url`, read from the book (any thread).
    func status(_ url: String) -> RelayStatusBook.RelayStatus? {
        lock.lock(); defer { lock.unlock() }
        return book[url]
    }

    private func record(_ change: (inout RelayStatusBook) -> Void) {
        lock.lock()
        change(&book)
        let schedule = !publishQueued
        publishQueued = true
        lock.unlock()
        guard schedule else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.publishEvery) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let snapshot = self.book.all
            self.publishQueued = false
            self.lock.unlock()
            self.statuses = snapshot
        }
    }

    // MARK: - Sockets (WebSocketClient)

    func dialing(_ url: String) { record { $0.dialing(url) } }
    func dialDropped(_ url: String) { record { $0.dialDropped(url) } }
    func opened(_ url: String, handshakeMs: Int?) { record { $0.opened(url, handshakeMs: handshakeMs) } }
    func closed(_ url: String, why: String?) { record { $0.closed(url, why: why) } }
    func failed(_ url: String, why: String) { record { $0.failed(url, why: why) } }

    /// Any frame a relay sent. EVENT, EOSE and the rest cost one prefix
    /// check and never take the lock.
    func frame(_ url: String, _ text: String) {
        guard RelayStatusBook.frameType(text) != nil else { return }
        record { $0.frame(url, text) }
    }

    // MARK: - Speed checks (RelayProbe)

    func probed(_ url: String, ms: Int) { record { $0.probed(url, ms: ms) } }
    func probeFailed(_ url: String, why: String) { record { $0.probeFailed(url, why: why) } }

    // MARK: - Sign-in (NIP-42)

    func signedIn(_ url: String) { record { $0.signedIn(url) } }
    func signInRefused(_ url: String, why: String) { record { $0.signInRefused(url, why: why) } }

    /// A DM read's NIP-42 step (`DMReadAuth`): asked, signed in or given up.
    func dmReadAuth(_ url: String, _ step: DMReadAuth.Step) {
        switch step {
        case .none: return
        case .sign, .ask, .signInEnded: record { $0.signInAsked(url) }
        case .resend: signedIn(url)
        // The app never signed (read-only account, signer declined, account
        // switched): the relay still asks, it didn't refuse (A-O9, as #2808).
        case .giveUp(let why) where why == DMReadAuth.notSigned: record { $0.signInAsked(url) }
        case .giveUp(let why): signInRefused(url, why: why)
        }
    }
}
