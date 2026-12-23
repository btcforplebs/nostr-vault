import Foundation

/// The rules behind the "who are you on Nostr" field: what was typed, what it
/// means, whether it can be used, and the account it stands for. Shared by
/// sign-in (`UseNostrKeyStep`) and Settings › Add Account, so both take the
/// same things with the same words. The Go calls are passed in, which keeps
/// this testable.
struct NostrKeyEntry {
    /// The button the person presses next, as the hints name it.
    enum Action { case signIn, addAccount }

    /// What the field turned out to hold.
    enum Resolved: Equatable {
        /// A public key: read-only.
        case readOnly(npub: String)
        /// A private key, and the password that locks it on this device.
        case key(npub: String, nsec: String, password: String)
        /// name@domain: `NIP05Lookup` finds the npub.
        case lookUp(name: String)
        /// A signer link, as typed.
        case signer(link: String)
    }

    struct Problem: Error, LocalizedError, Equatable {
        let text: String
        init(_ text: String) { self.text = text }
        var errorDescription: String? { text }
    }

    struct ModeLine: Equatable {
        enum Tone { case read, post, error }
        let tone: Tone
        let title: String
        let detail: String
    }

    var text = "" {
        didSet { if text != oldValue { password = "" } }
    }
    var password = ""
    var action: Action = .signIn
    /// A secret key's public key, both hex; nil when it isn't a usable key.
    let publicKey: (String) -> String?

    init(action: Action = .signIn, publicKey: @escaping (String) -> String?) {
        self.action = action
        self.publicKey = publicKey
    }

    var kind: IdentityInput { IdentityInput(text) }

    // MARK: Hints

    /// What the pasted thing means, in one line. Shape first (`IdentityInput`),
    /// then the checksum, so a cut-off key says so before Continue.
    var modeLine: ModeLine? {
        switch kind {
        case .empty: return nil
        case .publicKey, .secretKey:
            guard keyChecksumOK else {
                return ModeLine(tone: .error, title: "That doesn't look complete",
                                detail: "Check that you copied the whole key. npub and nsec keys are 63 characters.")
            }
        default: break
        }
        switch kind {
        case .publicKey:
            return ModeLine(tone: .read, title: "Read-only",
                            detail: "You can see your feed, notes and follows. Add your private key later in Settings to post.")
        case .nip05(let name):
            return ModeLine(tone: .read, title: "\(name) · read-only",
                            detail: action == .signIn
                                ? "We'll look this up when you continue. Add your private key later in Settings to post."
                                : "We'll look this up when you add it. Add your private key later in Settings to post.")
        case .secretKey:
            return ModeLine(tone: .post, title: "You can post",
                            detail: "Post, reply, DM and zap. Your key is saved encrypted on this device.")
        case .encryptedSecretKey:
            return ModeLine(tone: .post, title: "Encrypted key · you can post",
                            detail: "Enter the password you locked it with.")
        case .remoteSigner:
            return ModeLine(tone: .post, title: "Signer link · you can post",
                            detail: action == .signIn
                                ? "Continue connects to your signer app. It approves each post."
                                : "Add connects to your signer app. It approves each post.")
        case .hexKey, .unrecognised:
            return ModeLine(tone: .error, title: "That doesn't look right", detail: kind.hint ?? "")
        case .empty:
            return nil
        }
    }

    // MARK: Checks

    var needsPassword: Bool {
        switch kind {
        case .secretKey: return keyChecksumOK
        case .encryptedSecretKey: return true
        default: return false
        }
    }

    var isEncrypted: Bool {
        if case .encryptedSecretKey = kind { return true }
        return false
    }

    /// A one-character typo is a different, valid-looking key, so check it.
    var keyChecksumOK: Bool {
        switch kind {
        case .publicKey(let key):
            guard Bech32.hasValidChecksum(key), let d = Bech32.decode(key) else { return false }
            return d.hrp == "npub" && d.data.count == 32
        case .secretKey(let key):
            return derivedNpub(fromNsec: key) != nil && Bech32.hasValidChecksum(key)
        default:
            return true
        }
    }

    var isUsable: Bool {
        guard let line = modeLine else { return false }
        return line.tone != .error
    }

    var canContinue: Bool {
        guard isUsable else { return false }
        if needsPassword { return !password.isEmpty }
        return true
    }

    // MARK: Result

    /// What to sign in with or add; nil when the field isn't usable yet.
    /// - Parameter decrypt: opens an ncryptsec with a password, giving an nsec.
    func resolve(decrypt: (String, String) throws -> String) throws -> Resolved? {
        switch kind {
        case .publicKey(let key):
            return .readOnly(npub: key)
        case .nip05(let name):
            return .lookUp(name: name)
        case .secretKey(let key):
            guard let derived = derivedNpub(fromNsec: key) else { return nil }
            return .key(npub: derived, nsec: key, password: password)
        case .encryptedSecretKey(let key):
            guard let plain = try? decrypt(key, password) else {
                throw Problem("That password didn't unlock the key.")
            }
            guard let derived = derivedNpub(fromNsec: plain) else {
                throw Problem("That key didn't unlock. Check the password.")
            }
            return .key(npub: derived, nsec: plain, password: password)
        case .remoteSigner:
            return .signer(link: text.trimmingCharacters(in: .whitespacesAndNewlines))
        case .empty, .hexKey, .unrecognised:
            return nil
        }
    }

    private func derivedNpub(fromNsec value: String) -> String? {
        guard let decoded = Bech32.decode(value), decoded.hrp == "nsec", decoded.data.count == 32,
              let pk = publicKey(decoded.hexString),
              let pubData = Bech32.hexToData(pk) else { return nil }
        return Bech32.encode(hrp: "npub", data: pubData)
    }
}

/// name@domain to an npub (NIP-05: https://domain/.well-known/nostr.json?name=user).
enum NIP05Lookup {
    typealias Fetch = (URL) async throws -> (Data, URLResponse)

    static func npub(for name: String,
                     fetch: Fetch = { try await URLSession.shared.data(from: $0) }) async throws -> String {
        let parts = name.split(separator: "@", maxSplits: 1).map(String.init)
        let user = parts.count == 2 ? parts[0] : "_"
        let domain = parts.count == 2 ? parts[1] : name
        guard let url = URL(string: "https://\(domain)/.well-known/nostr.json?name=\(user)") else {
            throw NostrKeyEntry.Problem("That name@domain doesn't look right.")
        }
        let unreachable = NostrKeyEntry.Problem("Couldn't reach \(domain). Check your connection, or paste your npub.")
        guard let (data, response) = try? await fetch(url) else { throw unreachable }
        let notFound = NostrKeyEntry.Problem("Couldn't find \(name). Check the spelling, or paste your npub.")
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw notFound }
        guard let body = try? JSONSerialization.jsonObject(with: data) else { throw unreachable }
        guard let names = (body as? [String: Any])?["names"] as? [String: String],
              let hex = names[user], hex.count == 64, hex.allSatisfy(\.isHexDigit),
              let pubData = Bech32.hexToData(hex),
              let found = Bech32.encode(hrp: "npub", data: pubData) else { throw notFound }
        return found
    }
}
