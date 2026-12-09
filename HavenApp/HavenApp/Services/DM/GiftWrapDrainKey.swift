import Foundation

/// The key one gift-wrap drain opens its wraps with, looked up once.
///
/// Each wrap used to read the signing mode (a copy of the whole config) and
/// the key's stored password from the keychain, on the main actor: about
/// 0.7 ms a wrap, so a launch catching up on 2,400 DMs spent ~1.7 s of main
/// thread in `SystemKeychain.read` (Mac perf run 2026-12-09). A drain lasts
/// one backlog and belongs to one account (`switchGeneration`), so its first
/// lookup answers the rest. A failed lookup is not kept: the next wrap asks
/// again, as before.
///
/// Remove Local Key in the middle of a long backlog (`localKeyRemoved`)
/// drops the kept key: the next wrap looks up again and finds no key (or the
/// bunker), instead of opening the rest of the backlog with the deleted one.
@MainActor
final class GiftWrapDrainKey {
    private enum State {
        case unknown
        /// nil for a bunker account: the signer opens the wrap.
        case known(String?)
    }

    /// Bumped by every Remove Local Key; each drain compares it with the
    /// count its kept key was looked up under.
    private static var removals: UInt64 = 0

    /// A local key was deleted: no drain keeps using the key it holds.
    static func localKeyRemoved() { removals &+= 1 }

    private var state = State.unknown
    private var keptUnder: UInt64 = 0

    /// The private key to open with, or nil when a bunker does it.
    /// `isBunker` and `lookUp` are only asked when nothing is kept.
    func privateKey(isBunker: () -> Bool, _ lookUp: () async throws -> String) async throws -> String? {
        while true {
            if case .known(let key) = state, keptUnder == Self.removals { return key }
            state = .unknown
            let removalsBefore = Self.removals
            if isBunker() {
                state = .known(nil)
                keptUnder = removalsBefore
                return nil
            }
            let key = try await lookUp()
            // Removed while the lookup ran: that key is the deleted one.
            guard removalsBefore == Self.removals else { continue }
            state = .known(key)
            keptUnder = removalsBefore
            return key
        }
    }
}
