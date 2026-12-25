import Foundation

/// Which try at a sign-in button is the current one. A cancelled connect can
/// end after the next has begun, and must not reset it.
struct SignInTries {
    private var latest = 0
    private var running: Int?

    mutating func begin() -> Int {
        latest += 1
        running = latest
        return latest
    }
    mutating func cancel() { running = nil }
    func isCurrent(_ id: Int) -> Bool { running == id }
}

/// The saved config, as the signer flows need it. `ConfigService` is the real one.
@MainActor
protocol SignerPairingStore: AnyObject {
    var config: HavenConfig { get set }
    func save()
}

/// Sign-in's signer connect. The connect reads the shared signer fields, so
/// they are written first; cancelled, they go straight back to what they were
/// and nothing the signer says later is used.
@MainActor
struct SetupSignerPairing {
    let store: SignerPairingStore
    /// Connects with the shared fields. Returns the signer's account, hex.
    let connect: @MainActor () async throws -> String
    /// A cancelled connect ended: closes what it opened to this signer.
    let closeLate: @MainActor (_ host: String) -> Void

    private static var latest = 0
    /// The fields from before the try now running.
    private static var saved: Fields?

    /// Setup only: once it is done the shared fields are the live account's,
    /// and a setup window left open must not touch them.
    func pair(_ write: (inout HavenConfig) -> Void) async throws -> String {
        guard !store.config.hasCompletedSetup else { throw CancellationError() }
        Self.latest += 1
        let this = Self.latest
        // Straight after a Cancel that hasn't put the fields back yet, the
        // cancelled try's are still there: keep the ones from before it.
        let before = Self.saved ?? Fields(store.config)
        Self.saved = before
        write(&store.config)
        store.config.signingMode = "nip46"
        store.save()
        let host = store.config.nip46SignerPubkey
        do {
            let pubkey = try await UnstoppableWork.value(of: connect, late: { closeLate(host) })
            guard this == Self.latest else {
                // A newer try replaced this one while it connected: the
                // shared fields are that one's now.
                closeLate(host)
                throw CancellationError()
            }
            Self.saved = nil
            guard !store.config.hasCompletedSetup else {
                closeLate(host)
                throw CancellationError()
            }
            return pubkey
        } catch {
            guard this == Self.latest else { throw error }
            Self.saved = nil
            guard !store.config.hasCompletedSetup else { throw error }
            if error is CancellationError {
                before.write(to: &store.config)
                store.save()
            } else {
                store.config.signingMode = "local"
            }
            throw error
        }
    }

    /// The shared signer fields setup writes.
    struct Fields: Equatable {
        private let mode, setup, uri, signer, relay, secret, clientSecret, clientPubkey: String

        init(_ c: HavenConfig) {
            mode = c.signingMode
            setup = c.setupMode
            uri = c.nip46BunkerURI
            signer = c.nip46SignerPubkey
            relay = c.nip46RelayURL
            secret = c.nip46Secret
            clientSecret = c.nip46ClientSecretKey
            clientPubkey = c.nip46ClientPubkey
        }

        func write(to c: inout HavenConfig) {
            c.signingMode = mode
            c.setupMode = setup
            c.nip46BunkerURI = uri
            c.nip46SignerPubkey = signer
            c.nip46RelayURL = relay
            c.nip46Secret = secret
            c.nip46ClientSecretKey = clientSecret
            c.nip46ClientPubkey = clientPubkey
        }
    }
}
