import Foundation
import Combine

/// The one same-phone Meshign sign-in in flight (spec §1.1): the NIP-46
/// client key Meshign is asked to pre-bind, and Meshign's answer when the
/// `nostrvault://signer` link comes back. An answer with no sign-in in flight
/// (or after 5 minutes) is dropped: another app can't sign us in by itself.
@MainActor
final class MeshignSignIn: ObservableObject {
    static let shared = MeshignSignIn()

    /// Meshign's bundle ID as shipped. iOS names the app that opened a link
    /// only when it has the same developer team as this one, which Meshign's
    /// TestFlight builds do.
    nonisolated static let meshignBundleID = "dev.nostr.ClaveFIPS"

    struct Pending {
        let clientSecretKey: String
        let clientPubkey: String
        let started: Date
    }

    private(set) var pending: Pending?
    /// Meshign's bunker link for the pending sign-in.
    @Published private(set) var answer: (link: String, pending: Pending)?

    /// A new client key, and the `meshign://connect` link to open with it.
    func start() -> URL? {
        guard let c = GenerateKeyPairC() else { return nil }
        let pair = String(cString: c)
        free(c)
        let parts = pair.split(separator: ":").map(String.init)
        guard parts.count == 2, let url = MeshignSignInLink.connectURL(clientPubkey: parts[1]) else { return nil }
        pending = Pending(clientSecretKey: parts[0], clientPubkey: parts[1], started: Date())
        answer = nil
        return url
    }

    func cancel() { pending = nil; answer = nil }

    /// `nostrvault://signer?link=…`. True when the URL was one (taken or dropped).
    /// `opener` is the app iOS says opened it. Only Meshign's answer counts;
    /// any other is dropped and the sign-in keeps waiting.
    @discardableResult
    func handle(_ url: URL, from opener: String?) -> Bool {
        guard MeshignSignInLink.isReturn(url) else { return false }
        guard opener == Self.meshignBundleID else { return true }
        guard let p = pending, Date().timeIntervalSince(p.started) < MeshignSignInLink.pendingLife,
              let link = MeshignSignInLink.bunkerLink(from: url) else { return true }
        pending = nil
        answer = (link, p)
        return true
    }
}
