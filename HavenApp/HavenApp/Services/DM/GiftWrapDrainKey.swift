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
@MainActor
final class GiftWrapDrainKey {
    private enum State {
        case unknown
        /// nil for a bunker account: the signer opens the wrap.
        case known(String?)
    }

    private var state = State.unknown

    /// The private key to open with, or nil when a bunker does it.
    func privateKey(_ lookUp: () async throws -> String) async throws -> String? {
        if case .known(let key) = state { return key }
        if ConfigService.shared.config.activeSigningMode() == "nip46" {
            state = .known(nil)
            return nil
        }
        let key = try await lookUp()
        state = .known(key)
        return key
    }
}
