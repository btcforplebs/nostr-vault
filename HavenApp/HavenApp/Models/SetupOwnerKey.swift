import Foundation

/// What setup does with the owner key already saved in config, each time it
/// saves (bug hunt 2026-11-05 #2/#3). A key from an earlier way through setup
/// used to stay saved next to a different npub, so an npub-only (read-only)
/// account could sign as someone else, and "New to Nostr" after a pasted nsec
/// reused that real key and overwrote its profile and relay list.
///
/// Pure Foundation so MediaLogicTests can test it.
enum SetupOwnerKey {
    /// The saved key, compared with the npub setup is saving.
    enum Stored: Equatable {
        case none
        /// It is the key for that npub.
        case matches
        /// It is some other account's key.
        case other
        /// It can't be read here (no keychain password): left alone, it can't
        /// sign anyway.
        case unreadable
    }

    enum Action: Equatable {
        /// Encrypt and save the key typed this run.
        case write
        case keep
        /// Remove the saved key (and its keychain password).
        case clear
    }

    /// `typedKey`: setup holds an nsec from this run; `hasPassword`: and the
    /// password to encrypt it; `signer`: a remote signer (NIP-46) was chosen;
    /// `npubKnown`: setup has an npub to compare with (none yet at the front
    /// door, where nothing may be cleared).
    static func action(typedKey: Bool, hasPassword: Bool, signer: Bool, npubKnown: Bool, stored: Stored) -> Action {
        if typedKey && hasPassword && !signer { return .write }
        guard npubKnown else { return .keep }
        return stored == .other ? .clear : .keep
    }

    /// Whether an encrypted copy of the saved key is kept first
    /// (SetupKeyCopies): always, unless the same account's key is written
    /// again. A key nobody can open stays where it is beside another account;
    /// it is copied then, while the npub saved with it is still its own.
    static func needsCopy(_ action: Action, stored: Stored, sameNpub: Bool) -> Bool {
        action == .keep ? stored == .unreadable && !sameNpub : stored == .other || stored == .unreadable
    }

    /// Picking another way in at the front door starts over: keys typed or
    /// generated for the earlier way are not this one's. The same way again
    /// keeps them (a generated key may already be written down).
    static func resetsTypedKeys<Way: Equatable>(from previous: Way?, to next: Way) -> Bool {
        guard let previous else { return false }
        return previous != next
    }
}

/// The key "Create an account" makes. It is kept from just before it is shown
/// until setup is done, in the keychain only, so a quit between "Back up your
/// key" and the lock step comes back with the key the person wrote down
/// (settings bug 43). Nothing here touches the saved account or logs a key.
///
/// Within one run it is made once and handed back every time after, even
/// after a detour through Bring an account (stale spare, 2026-11-22).
@MainActor
struct SetupNewKey {
    typealias Pair = (npub: String, nsec: String)

    /// This device only, and outside the widget's group, as every item
    /// CredentialStore writes. A factory reset clears it with the rest.
    static let account = "setup-new-key"

    enum Failure: LocalizedError {
        case notRead, notKept, notRemoved
        var errorDescription: String? {
            switch self {
            case .notRead: return "The key you made earlier could not be read, so no new one was made. Try again."
            case .notKept: return "Your new key could not be kept safely on this device, so it isn't shown yet. Try again."
            case .notRemoved: return "The key you made earlier could not be removed. Try again."
            }
        }
    }

    /// A secret key's public key, both hex.
    private let publicKey: (String) -> String?
    private let keychain: CredentialKeychain
    private let privateGroup: String?

    private(set) var pair: Pair?
    private var kept = false

    init(publicKey: @escaping (String) -> String?, keychain: CredentialKeychain = SystemKeychain(),
         privateGroup: String? = CredentialStore.privateGroup) {
        self.publicKey = publicKey
        self.keychain = keychain
        self.privateGroup = privateGroup
    }

    /// Whether an earlier run showed a key and never finished: the person is
    /// asked about it before anything is made.
    func hasEarlier() throws -> Bool {
        try pair == nil && stored() != nil
    }

    /// The earlier run's key is this run's.
    mutating func carryOn() throws {
        pair = try stored()
        kept = pair != nil
    }

    mutating func startOver() throws {
        try forget()
        pair = nil
    }

    /// The key made earlier this run, else a new one from `make`. Not shown
    /// to anyone yet, so not kept yet.
    mutating func take(orMake make: () -> Pair?) -> Pair? {
        if pair == nil { pair = make() }
        return pair
    }

    /// The key to show, safely in the keychain. nil when `make` could not
    /// make one; throws when it is not kept, and it must not be shown then.
    mutating func keep(orMake make: () -> Pair?) throws -> Pair? {
        if kept, let pair { return pair }
        // Another setup window showed one since: that is the key now.
        if let other = try stored() {
            pair = other
            kept = true
            return other
        }
        guard let ours = take(orMake: make) else { return nil }
        guard CredentialStore.store(ours.nsec, account: Self.account, in: keychain, privateGroup: privateGroup),
              lookUp().password == ours.nsec else { throw Failure.notKept }
        kept = true
        return ours
    }

    /// Removes it from the keychain: setup is done, or starts over.
    mutating func forget() throws {
        guard CredentialStore.delete(account: Self.account, in: keychain) else { throw Failure.notRemoved }
        kept = false
    }

    /// At launch: one a crash left behind just after setup was done. Goes by
    /// the config as config.json has it, before a halfway setup is finished
    /// in memory: until that is saved, this may be the only copy. It is also
    /// when setup counts as done (from .env) with this account but no key.
    mutating func forgetAtLaunch(_ loaded: HavenConfig, loadFailed: Bool) {
        guard loaded.hasCompletedSetup, !loadFailed else { return }
        if loaded.ownerNcryptsec.isEmpty, loaded.ownerNsec.isEmpty {
            // One that can't be read now is looked at again next launch.
            guard let kept = try? stored(), kept.npub != loaded.ownerNpub else { return }
        }
        try? forget()
    }

    /// Whether config.json, as read back, holds the finished account. A save
    /// that failed (a full disk) leaves the kept key as the only copy.
    static func isDone(_ live: HavenConfig, onDisk data: Data?) -> Bool {
        guard let data, let saved = try? JSONDecoder().decode(HavenConfig.self, from: data) else { return false }
        return saved.hasCompletedSetup && saved.ownerNpub == live.ownerNpub
            && saved.ownerNcryptsec == live.ownerNcryptsec
    }

    private func lookUp() -> (password: String?, status: OSStatus) {
        CredentialStore.lookUp(account: Self.account, in: keychain, privateGroup: privateGroup)
    }

    private func stored() throws -> Pair? {
        let read = lookUp()
        // A keychain that refuses now may answer later: a second key made
        // meanwhile would not match the backup.
        if read.password == nil, read.status == errSecItemNotFound { return nil }
        guard let nsec = read.password, let hex = NpubValidation.hexSecretKey(fromNsec: nsec),
              let npub = publicKey(hex).flatMap(Bech32.hexToData).flatMap({ Bech32.encode(hrp: "npub", data: $0) }) else {
            throw Failure.notRead
        }
        return (npub, nsec)
    }
}
