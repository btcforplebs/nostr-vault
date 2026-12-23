import CryptoKit
import Foundation

/// Adding this device to a vault on an Archy box
/// (PLANS/NV_ARCHY_CONTRACT_2026_12_22 §2-3). Pure: the link from the
/// vault's own setup page, the request this device's mesh key signs, and the
/// check that the answer came from the vault that made the code.
struct ArchySetup: Equatable {
    let link: ArchyVaultLink
    /// One-time, 32 lower-case hex. Never saved, sent or logged.
    let code: String
    let expires: Int64
    /// The box's address at home: a hint for adding the box in FIPS Node.
    /// Nothing for the vault ever goes to it.
    let host: String?

    static let path = "/archy/v1/devices"

    enum Refusal: Error, Equatable {
        /// Archy's own QR logs in to the whole box: never read.
        case archyLogin
        case notSetup
        case newer
        case broken
        case expired
        case otherAccount
        case nodeOff
        case noDeviceKey
        case unreachable
        case wrongCode
        case notReady
        case refused
        case badProof

        var message: String {
            switch self {
            case .archyLogin: return "That code signs in to your whole Archy box. Scan the one on Nostr Vault's setup page instead."
            case .notSetup: return "That isn't a code from Nostr Vault's setup page on Archy."
            case .newer: return "This vault is newer than this app. Update Nostr Vault, then scan again."
            case .broken: return "That code is damaged. Open the setup page again for a new one."
            case .expired: return "That code has run out. Open the setup page again for a new one."
            case .otherAccount: return "This vault belongs to an account that isn't on this device. Nothing was sent to it."
            case .nodeOff: return "Turn on FIPS Node on this device, then try again."
            case .noDeviceKey: return "This device's own key couldn't be read. Try again."
            case .unreachable: return "Can't reach the box. Check that it's on, and that it's added in FIPS Node."
            case .wrongCode: return "That code was already used or has run out. Open the setup page again for a new one."
            case .notReady: return "The vault is still starting, or has no owner yet. Try again in a moment."
            case .refused: return "The vault didn't accept this device. Check the clock on both, then scan a new code."
            case .badProof: return "The answer didn't come from the vault that made this code. Nothing was saved."
            }
        }
    }

    // MARK: The link

    static func parse(_ text: String, now: Date = Date()) -> Result<ArchySetup, Refusal> {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased() else { return .failure(.notSetup) }
        if scheme == "archipelago" { return .failure(.archyLogin) }
        guard scheme == "nostrvault", parts.host?.lowercased() == "archy", parts.path.isEmpty || parts.path == "/" else {
            return .failure(.notSetup)
        }
        var values: [String: String] = [:]
        for item in parts.queryItems ?? [] {
            // A field twice could read differently here and on the page.
            guard values.updateValue(item.value ?? "", forKey: item.name) == nil else { return .failure(.broken) }
        }
        guard let v = values["v"] else { return .failure(.broken) }
        guard v == "1" else { return .failure(.newer) }
        guard let port = values["port"].flatMap({ Int($0) }), let exp = values["exp"].flatMap({ Int64($0) }),
              let code = values["code"], isHex(code, count: 32),
              let link = ArchyVaultLink(nodeNpub: values["node"] ?? "", port: port,
                                        vaultID: values["vault"] ?? "", ownerNpub: values["owner"] ?? "") else {
            return .failure(.broken)
        }
        guard exp > Int64(now.timeIntervalSince1970) else { return .failure(.expired) }
        let host = values["host"].flatMap { $0.isEmpty ? nil : $0 }
        return .success(ArchySetup(link: link, code: code, expires: exp, host: host))
    }

    static func isHex(_ text: String, count: Int) -> Bool {
        text.utf8.count == count && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    // MARK: The request

    static func body(name: String, role: MeshDeviceRole) -> Data {
        let name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        let object: [String: Any] = ["v": 1, "name": name, "role": role.rawValue]
        return (try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys)) ?? Data()
    }

    /// The tags of the kind 27235 this device's mesh key signs, dated
    /// `createdAt` exactly. The code itself is never in them.
    func tags(base: URL, body: Data, deviceHex: String, createdAt: Int64) -> [[String]]? {
        guard let vaultHex = Self.hex(npub: link.vaultID), Self.isHex(deviceHex, count: 64),
              let host = base.host, let scheme = base.scheme else { return nil }
        // Without the base's own path: it holds the loopback token.
        let port = base.port.map { ":\($0)" } ?? ""
        return [["u", "\(scheme)://\(host)\(port)\(Self.path)"], ["method", "POST"], ["p", link.vaultID],
                ["payload", SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()],
                ["proof", Self.addProof(code: code, vaultHex: vaultHex, deviceHex: deviceHex, createdAt: createdAt)]]
    }

    static func addProof(code: String, vaultHex: String, deviceHex: String, createdAt: Int64) -> String {
        hmac(code, "nv-archy-add-v1\n\(vaultHex)\n\(deviceHex)\n\(createdAt)").map { String(format: "%02x", $0) }.joined()
    }

    static func okProof(code: String, vaultHex: String, deviceHex: String, eventID: String) -> String {
        hmac(code, okText(vaultHex, deviceHex, eventID)).map { String(format: "%02x", $0) }.joined()
    }

    private static func okText(_ vaultHex: String, _ deviceHex: String, _ eventID: String) -> String {
        "nv-archy-ok-v1\n\(vaultHex)\n\(deviceHex)\n\(eventID)"
    }

    private static func hmac(_ code: String, _ text: String) -> HMAC<SHA256>.MAC {
        HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: Data(code.utf8)))
    }

    static func hex(npub: String) -> String? {
        guard Bech32.hasValidChecksum(npub), let d = Bech32.decode(npub), d.hrp == "npub", d.data.count == 32 else { return nil }
        return d.hexString.lowercased()
    }

    // MARK: The answer

    /// Nil when the vault took this device and proved it made the code, else
    /// why not.
    func refusal(status: Int, reply: Data, deviceHex: String, eventID: String) -> Refusal? {
        guard status == 200 else {
            switch status {
            case 403: return .wrongCode
            case 503: return .notReady
            case 400, 401, 409: return .refused
            default: return .unreachable
            }
        }
        guard let r = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any],
              r["v"] as? Int == 1, r["ok"] as? Bool == true,
              r["vault"] as? String == link.vaultID, r["owner"] as? String == link.ownerNpub,
              let vaultHex = Self.hex(npub: link.vaultID), let proof = r["proof"] as? String,
              Self.isHex(proof, count: 64),
              let mac = Bech32.hexToData(proof),
              HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: Data(Self.okText(vaultHex, deviceHex, eventID).utf8),
                                                     using: SymmetricKey(data: Data(code.utf8)))
        else { return .badProof }
        return nil
    }
}

// MARK: - Adding this device

extension ArchySetup {
    /// What the add needs from the app, so tests can stand in for it.
    struct Steps {
        /// This device's mesh key, 64 hex; nil without one.
        var deviceHex: () async -> String?
        /// The base that reaches the vault (ArchyVaultRoute), nil when FIPS Node is off.
        var base: (ArchyVaultLink) async -> URL?
        /// A kind 27235 by the mesh key: its id, and the header's base64.
        var sign: (_ tags: [[String]], _ createdAt: Int64) async -> (id: String, auth: String)?
        /// One POST: the status and body, or nil when nothing answered.
        var post: (_ url: URL, _ auth: String, _ body: Data) async -> (status: Int, body: Data)?
        var pause: () async -> Void = { try? await Task.sleep(nanoseconds: 2_000_000_000) }
        var now: () -> Date = Date.init
    }

    static let tries = 6

    /// Asks the vault to take this device. Nil when it did and proved it made
    /// the code: only then may the link be saved. `accounts` are this app's
    /// npubs: a vault of anyone else's is refused before anything is sent.
    func add(accounts: [String], name: String, role: MeshDeviceRole, steps: Steps) async -> Refusal? {
        guard accounts.contains(where: { $0.lowercased() == link.ownerNpub }) else { return .otherAccount }
        guard let device = await steps.deviceHex() else { return .noDeviceKey }
        // The account key is never a device: the vault would refuse it too.
        guard !accounts.contains(where: { Self.hex(npub: $0.lowercased()) == device }) else { return .noDeviceKey }
        let body = Self.body(name: name, role: role)
        var last = Refusal.nodeOff
        for attempt in 0..<Self.tries {
            if attempt > 0 { await steps.pause() }
            if Task.isCancelled { return last }
            let at = Int64(steps.now().timeIntervalSince1970)
            guard at < expires else { return attempt == 0 ? .expired : last }
            // The first way through the mesh can take a few tries.
            guard let base = await steps.base(link) else { continue }
            last = .unreachable
            guard let tags = tags(base: base, body: body, deviceHex: device, createdAt: at),
                  let signed = await steps.sign(tags, at) else { return .noDeviceKey }
            guard let reply = await steps.post(base.appendingPathComponent(String(Self.path.dropFirst())), signed.auth, body) else { continue }
            guard let why = refusal(status: reply.status, reply: reply.body, deviceHex: device, eventID: signed.id) else { return nil }
            last = why
            // A lost answer or a vault still starting: the same device may
            // ask again with the same code (contract §3).
            guard why == .unreachable || why == .notReady else { return why }
        }
        return last
    }
}
