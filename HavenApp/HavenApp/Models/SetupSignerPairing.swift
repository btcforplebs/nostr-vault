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
    /// A signer that connected, and exactly what it connected with. The
    /// window keeps it: the shared fields may be another window's by the time
    /// this account is saved.
    struct Connected: Equatable {
        /// The signer's account, hex.
        let pubkey: String
        let fields: Fields
    }

    /// Connects with the shared fields. Returns the signer's account, hex.
    let connect: @MainActor () async throws -> String
    /// A cancelled connect ended: closes what it opened to this signer.
    let closeLate: @MainActor (_ host: String) -> Void

    private static var latest = 0
    /// The fields from before the try now running.
    private static var saved: Fields?

    /// Setup only: once it is done the shared fields are the live account's,
    /// and a setup window left open must not touch them.
    func pair(_ write: (inout HavenConfig) -> Void) async throws -> Connected {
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
                // A newer try, or an account saved in another window, took
                // the shared fields while this one connected.
                closeLate(host)
                throw CancellationError()
            }
            Self.saved = nil
            guard !store.config.hasCompletedSetup else {
                closeLate(host)
                throw CancellationError()
            }
            return Connected(pubkey: pubkey, fields: Fields(store.config))
        } catch {
            guard this == Self.latest else {
                // The signer may have answered all the same (for an account
                // saved meanwhile). A cancelled one is closed when it ends.
                if !(error is CancellationError) { closeLate(host) }
                throw error
            }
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

    /// Puts what the account now in `config.ownerNpub` signs with in the
    /// shared fields: `signer` if it is that account's own, else none. Any
    /// other try still running, or connected since, is replaced; it closes
    /// its signer when it ends. `finishing`: also in the account's own entry,
    /// where nothing from an earlier try may stay.
    static func save(_ signer: Connected?, finishing: Bool, in config: inout HavenConfig) {
        latest += 1
        saved = nil
        let npub = config.ownerNpub
        config.clearGlobalBunkerFields()
        if let signer, signer.pubkey.lowercased() == NpubValidation.hexPubkey(fromNpub: npub)?.lowercased() {
            signer.fields.write(to: &config)
        }
        guard finishing else { return }
        config.accountBunkerConfigs[npub] = nil
        config.accountSigningModes[npub] = nil
        config.adoptGlobalBunkerConfigForOwner()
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
