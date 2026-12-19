import Foundation

/// One account's own relay lists (#3939): Read and Write (its kind 10002)
/// and DMs (its kind 10050), with when each last changed, as the owner's
/// `relayListUpdatedAt` / `dmRelaysUpdatedAt`. Empty = not known yet.
struct AccountRelayLists: Codable, Equatable {
    var read: [String] = []
    var write: [String] = []
    var dms: [String] = []
    var relayListUpdatedAt: Int64? = nil
    var dmRelaysUpdatedAt: Int64? = nil
}

extension HavenConfig {
    // MARK: - Relay lists per account (#3939)
    //
    // The owner's lists are the fields this config always had (`feedRelays`,
    // `blastrRelays`, `dmRelays` and their stamps), so a device with one
    // account reads and writes exactly what it did before. Every other
    // account has its own entry in `relayListsPerAccount`. Before, all
    // accounts shared the owner's lists, and Settings > Relays on a second
    // account edited (and tried to publish) the owner's.

    /// `npubOrHex` as the key `relayListsPerAccount` uses: lowercase hex.
    static func relayAccountKey(_ npubOrHex: String) -> String {
        let clean = npubOrHex.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.hasPrefix("npub1") { return Bech32.decode(clean)?.hexString.lowercased() ?? "" }
        return clean.lowercased()
    }

    /// Whether `npubOrHex` is the owner (or no account): their lists are the
    /// top-level fields.
    func isOwnerRelayAccount(_ npubOrHex: String) -> Bool {
        let key = Self.relayAccountKey(npubOrHex)
        return key.isEmpty || key == Self.relayAccountKey(ownerNpub)
    }

    /// The active account's key when it is not the owner; nil on the owner.
    var otherActiveRelayAccount: String? {
        let active = activeAccountNpub.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !active.isEmpty, !isOwnerRelayAccount(active) else { return nil }
        return Self.relayAccountKey(active)
    }

    /// The active account as an npub (signing takes one, Tron M1 #3942):
    /// what Settings > Relays edits and signs as. Hex is only the key of
    /// `relayListsPerAccount`.
    var activeRelayAccount: String {
        guard otherActiveRelayAccount != nil else { return ownerNpub }
        return activeAccountNpub.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `npubOrHex` as an npub, for signing; "" when it is neither.
    static func relayAccountNpub(_ npubOrHex: String) -> String {
        let clean = npubOrHex.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.hasPrefix("npub1") { return Bech32.decode(clean) == nil ? "" : clean }
        let hex = clean.lowercased()
        guard hex.count == 64, let bytes = Self.relayKeyBytes(hex) else { return "" }
        return Bech32.encode(hrp: "npub", data: bytes) ?? ""
    }

    private static func relayKeyBytes(_ hex: String) -> Data? {
        var data = Data(capacity: hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }

    /// `account`'s own lists: the owner's fields, or the account's entry.
    func relayLists(for account: String) -> AccountRelayLists {
        guard !isOwnerRelayAccount(account) else {
            return AccountRelayLists(read: feedRelays, write: blastrRelays, dms: dmRelays,
                                     relayListUpdatedAt: relayListUpdatedAt, dmRelaysUpdatedAt: dmRelaysUpdatedAt)
        }
        return relayListsPerAccount[Self.relayAccountKey(account)] ?? AccountRelayLists()
    }

    /// Sets `account`'s own lists and no one else's.
    mutating func setRelayLists(_ lists: AccountRelayLists, for account: String) {
        guard !isOwnerRelayAccount(account) else {
            feedRelays = lists.read
            blastrRelays = lists.write
            dmRelays = lists.dms
            relayListUpdatedAt = lists.relayListUpdatedAt
            dmRelaysUpdatedAt = lists.dmRelaysUpdatedAt
            return
        }
        let key = Self.relayAccountKey(account)
        guard !key.isEmpty else { return }
        relayListsPerAccount[key] = lists
    }

    /// `account`'s read relays, every HTTPS desktop Vault first. The
    /// owner's are `activeFeedRelays`; another account with no list yet
    /// reads from `fallbackRelays`, never the owner's.
    func feedRelays(forAccount account: String) -> [String] {
        guard !isOwnerRelayAccount(account) else { return activeFeedRelays }
        let own = relayLists(for: account).read
        return Self.withDesktopVaultsFirst(own.isEmpty ? Self.fallbackRelays : own, vaults: desktopVaultWssURLs)
    }

    /// `account`'s write relays, as `feedRelays(forAccount:)`. For another
    /// account each Desktop Vault goes in marked `?pulled=1`: a Vault is the
    /// owner's Mac or box, which would send a plain write on to its own
    /// blast list, the owner's (#3939, Tron M4). Marked, it keeps a copy and
    /// sends nothing.
    func blastrRelays(forAccount account: String) -> [String] {
        guard !isOwnerRelayAccount(account) else { return activeBlastrRelays }
        // A Vault the account lists itself goes in pulled too, never plain.
        let plain = Set(desktopVaultWssURLs.map(RelayMatrix.key))
        let own = relayLists(for: account).write.filter { !plain.contains(RelayMatrix.key($0)) }
        let vaults = desktopVaultWssURLs.map { PulledInjection.url($0)?.absoluteString ?? "" }.filter { !$0.isEmpty }
        return Self.withDesktopVaultsFirst(own.isEmpty ? Self.fallbackWriteRelays : own, vaults: vaults)
    }

    /// The active account's read relays (`feedRelays(forAccount:)`).
    var accountFeedRelays: [String] { feedRelays(forAccount: activeRelayAccount) }

    /// The active account's write relays (`blastrRelays(forAccount:)`).
    var accountBlastrRelays: [String] { blastrRelays(forAccount: activeRelayAccount) }

    /// Whose lists an event by `author` goes out on (#3939, Tron M2): its
    /// own account's when it is one of this device's accounts, so a second
    /// account's note never lands on the owner's write relays (that ties the
    /// two together); the active account's for anyone else's event (a
    /// rebroadcast) or no author. Returns the owner's npub or an account key.
    func broadcastAccount(forAuthor author: String) -> String {
        let key = Self.relayAccountKey(author)
        guard !key.isEmpty else { return activeRelayAccount }
        if isOwnerRelayAccount(key) { return ownerNpub }
        let device = Set(vaultWhitelistNpubs.map(Self.relayAccountKey))
        return device.contains(key) ? key : activeRelayAccount
    }

    /// Whether this device's relay (and the owner's vault) may send an event
    /// by `author` (#3939, Tron M3): their blast list is the owner's
    /// (`relays_blastr.json`, `publishForMe`), so only an event that goes out
    /// on the owner's lists (`broadcastAccount(forAuthor:)`). Any other is
    /// stored through `?pulled=1` and sent by the app alone.
    func ownRelayBlasts(author: String) -> Bool {
        isOwnerRelayAccount(broadcastAccount(forAuthor: author))
    }

    /// The write relays an event by `author` is sent to
    /// (`broadcastAccount(forAuthor:)`), `fallbackWriteRelays` when empty.
    func writeRelays(forAuthor author: String) -> [String] {
        let relays = blastrRelays(forAccount: broadcastAccount(forAuthor: author))
        return relays.isEmpty ? Self.fallbackWriteRelays : relays
    }

    /// `account`'s DM inbox: the owner's `dmInboxRelays` (Haven inbox
    /// first), another account's own `dms`, or `cached` (its last published
    /// kind 10050 seen), or the starter relays when none is known. The
    /// owner's Haven inbox only takes DMs addressed to the owner.
    func dmInboxRelays(for account: String, cached: [String]? = nil) -> [String] {
        guard !isOwnerRelayAccount(account) else { return dmInboxRelays }
        let own = relayLists(for: account).dms
        if !own.isEmpty { return own }
        if let cached, !cached.isEmpty { return cached }
        return Self.starterRelays
    }

    /// Makes a published relay list (kind 10002) `account`'s own, as
    /// `adoptRelayList` does for the owner. Returns whether a list changed.
    @discardableResult
    mutating func adoptRelayList(read: [String], write: [String], publishedAt: Int64, for account: String,
                                 now: Int64 = Int64(Date().timeIntervalSince1970)) -> Bool {
        guard !isOwnerRelayAccount(account) else {
            return adoptRelayList(read: read, write: write, publishedAt: publishedAt, now: now)
        }
        // The same rules, run on a copy holding this account's lists.
        var scratch = self
        let mine = relayLists(for: account)
        scratch.feedRelays = mine.read
        scratch.blastrRelays = mine.write
        scratch.relayListUpdatedAt = mine.relayListUpdatedAt
        let changed = scratch.adoptRelayList(read: read, write: write, publishedAt: publishedAt, now: now)
        guard scratch.relayListUpdatedAt != mine.relayListUpdatedAt || changed else { return false }
        var next = mine
        next.read = scratch.feedRelays
        next.write = scratch.blastrRelays
        next.relayListUpdatedAt = scratch.relayListUpdatedAt
        setRelayLists(next, for: account)
        return changed
    }

    // MARK: - Blossom Mirrors Configuration

    /// A saved address source as read: "custom" stays, anything else (the
    /// removed "owner", nil, a value from a newer app) is "detected".
    static func fipsAddressSource(_ saved: String?) -> String {
        saved == "custom" ? "custom" : "detected"
    }

    /// Builds the .fips Blossom URL from the configured source, or nil if FIPS publishing is disabled.
    func fipsBlossomURL(detectedNpub: String? = nil) -> String? {
        guard fipsPublishEnabled else { return nil }
        // The account npub is never a mesh address (Tron S3): anything but
        // "custom" is the detected one.
        let npub: String
        if fipsAddressSource == "custom" {
            npub = fipsCustomNpub.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            guard let detected = detectedNpub, !detected.isEmpty else { return nil }
            npub = detected
        }
        let clean = npub.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.hasPrefix("npub1") else { return nil }
        return "http://\(clean).fips:\(relayPort)"
    }

    /// The address to use for a configured Blossom server, or nil to skip it.
    ///
    /// nostr.build's website (`nostr.build`, `<name>.nostr.build`) is not a
    /// Blossom server: it answers every upload with its home page. Its Blossom
    /// server is `blossom.nostr.build`, which files the upload under the
    /// uploader's own `<npub>.blossom.band` link, so people who type their
    /// nostr.build address get that server instead of a failed upload.
    /// nostr.band's media server is gone (`blossom.nostr.band` is NXDOMAIN,
    /// `nostr.band` doesn't accept connections — checked 2026-10-16), so it is
    /// skipped rather than timed out on every post.
    static func blossomUploadServer(_ configured: String) -> String? {
        let trimmed = configured.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let host = URLComponents(string: trimmed)?.host?.lowercased(), !host.isEmpty else { return trimmed }
        if host == "nostr.band" || host.hasSuffix(".nostr.band") { return nil }
        if (host == "nostr.build" || host.hasSuffix(".nostr.build")) && host != "blossom.nostr.build" {
            return "https://blossom.nostr.build"
        }
        return trimmed
    }

    /// Active Blossom mirrors with optional FIPS URL appended last (clearnet-first per BUD-14).
    func activeBlossomMirrors(detectedNpub: String? = nil) -> [String] {
        var mirrors: [String] = []
        for configured in blossomMirrors {
            if let server = Self.blossomUploadServer(configured), !mirrors.contains(server) {
                mirrors.append(server)
            }
        }
        // Every HTTPS desktop Vault, in list order, after the owner's
        // servers, not first: their order stays first (Logen, 2026-10-31).
        for vault in desktopVaultHttpsURLs where !mirrors.contains(vault) {
            mirrors.append(vault)
        }
        if let fipsURL = fipsBlossomURL(detectedNpub: detectedNpub), !mirrors.contains(fipsURL) {
            mirrors.append(fipsURL)
        }
        return mirrors
    }

    /// Active Blossom mirrors (convenience, no detected FIPS npub).
    var activeBlossomMirrors: [String] {
        activeBlossomMirrors(detectedNpub: nil)
    }

    /// Where a delete of one of the owner's files goes: the configured
    /// mirrors, the owner's server list (kind 10063) and the server in the
    /// photo's own link, once each. A file can sit on a server this device
    /// never uploaded to (the home vault passes uploads on to the 10063
    /// list), so deleting from the configured mirrors alone left it public.
    /// `includeHomeVault` false is "Delete from mirrors": no home-network or
    /// mesh server is a target (LAN, `.local`, `.fips`, `fipsmesh://`, the
    /// configured Mac and FIPS address), since any of them may be one of the
    /// owner's vaults. A vault with a public https name (another phone's Mac
    /// in 10063) looks like a mirror here; `vaultCheckVerdict` catches it
    /// before the delete is sent.
    /// A mesh address (`.fips`, `fipsmesh://`) is never a target, either way:
    /// Delete everywhere reaches those devices over the mesh
    /// (`MeshDeleteTargets`), and an HTTP delete to one only leaked its name
    /// to DNS and failed.
    func blossomDeleteTargets(ownerServerList: [String], photoURL: URL?, includeHomeVault: Bool,
                              detectedNpub: String? = nil) -> [String] {
        var candidates = activeBlossomMirrors(detectedNpub: detectedNpub)
        candidates += ownerServerList.compactMap(Self.blossomUploadServer)
        if let photoServer = Self.blossomServerOrigin(of: photoURL),
           let server = Self.blossomUploadServer(photoServer) {
            candidates.append(server)
        }
        // The slot stays a home until P4 retires it, so a lost Vault list can
        // never send a delete to the owner's Mac (Tron M1, #2500).
        let homeVault = Set((desktopVaultHttpsURLs + [macRelayHttpsURL, fipsBlossomURL(detectedNpub: detectedNpub) ?? ""])
            .filter { !$0.isEmpty }.map(Self.blossomServerKey))
        var seen = Set<String>()
        var targets: [String] = []
        for server in candidates {
            let key = Self.blossomServerKey(server)
            guard !key.isEmpty, !seen.contains(key) else { continue }
            seen.insert(key)
            if MeshDeleteTargets.isMeshAddress(server) { continue }
            if !includeHomeVault && (homeVault.contains(key) || Self.isHomeNetworkServer(server)) { continue }
            targets.append(server)
        }
        return targets
    }

    /// `scheme://host[:port]` of a photo link on an outside server, or nil
    /// for this device's own relay (loopback) and mesh (.fips) links: those
    /// copies are the local and home-vault ones, deleted on their own.
    static func blossomServerOrigin(of url: URL?) -> String? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        if ["localhost", "127.0.0.1", "0.0.0.0", "::1"].contains(host) || host.hasSuffix(".fips") { return nil }
        return url.port.map { "\(scheme)://\(host):\($0)" } ?? "\(scheme)://\(host)"
    }

    /// One server however it was typed: case, trailing slashes, http vs
    /// https (deletes go over https anyway) and a spelled-out default port
    /// don't make a second server.
    static func blossomServerKey(_ server: String) -> String {
        var key = server.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if key.hasPrefix("http://") { key = "https://" + key.dropFirst("http://".count) }
        while key.hasSuffix("/") { key.removeLast() }
        for port in [":443", ":80"] where key.hasSuffix(port) { key.removeLast(port.count) }
        return key
    }

    /// A server only the owner's own devices can be on: a mesh entry or
    /// address, or a home-network host (LAN IP, `.local`, `.lan`, `.ts.net`,
    /// loopback). Those are vault addresses, never a public mirror.
    static func isHomeNetworkServer(_ server: String) -> Bool {
        let trimmed = server.trimmingCharacters(in: .whitespacesAndNewlines)
        guard HomeVaultLogic.isReachableWithoutMesh(trimmed),
              let host = URLComponents(string: trimmed)?.host, !host.isEmpty else { return true }
        return isPrivateNetworkHost(host)
    }

    /// What a server's NIP-11 answer says about deleting from it with
    /// "Delete from mirrors".
    enum VaultCheckVerdict: Equatable {
        /// Not one of the owner's vaults: delete there.
        case mirror
        /// A Haven relay run by the owner: one of their vaults, keep its copy.
        case ownVault
        /// No answer: it may be a vault, so nothing is sent there.
        case unknown
    }

    /// `info` is the body a server sent back for `Accept:
    /// application/nostr+json` at its root, or nil when it didn't answer.
    /// Every vault's relay names its owner as `pubkey` (OUTBOX_RELAY_NPUB),
    /// whatever address it is reached by, so this catches a vault listed
    /// under a name this device has never seen. Public media servers answer
    /// with a page, an error or someone else's key.
    static func vaultCheckVerdict(info: Data?, ownerHex: String) -> VaultCheckVerdict {
        guard let info else { return .unknown }
        guard let object = try? JSONSerialization.jsonObject(with: info) as? [String: Any],
              let pubkey = object["pubkey"] as? String else { return .mirror }
        let owner = ownerHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !owner.isEmpty else { return .unknown }
        return pubkey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == owner ? .ownVault : .mirror
    }

    /// Active feed relays, with every HTTPS desktop Vault first.
    var activeFeedRelays: [String] {
        Self.withDesktopVaultsFirst(feedRelays, vaults: desktopVaultWssURLs)
    }

    /// Active blastr relays, with every HTTPS desktop Vault first.
    var activeBlastrRelays: [String] {
        Self.withDesktopVaultsFirst(blastrRelays, vaults: desktopVaultWssURLs)
    }

    /// What the vault reads from: the owner's read and write relays plus
    /// their own extra importing picks. No hidden seed list (VaultSeedRelays).
    var vaultSeedRelays: [String] {
        VaultSeedRelays.vaultSeeds(read: feedRelays, write: blastrRelays, chosen: importSeedRelays)
    }

    /// Active import seed relays, with every HTTPS desktop Vault first.
    var activeImportSeedRelays: [String] {
        Self.withDesktopVaultsFirst(vaultSeedRelays, vaults: desktopVaultWssURLs)
    }

    /// `relays` with each Vault relay not already in it put in front, in
    /// Vault list order. One already listed keeps its place, as the slot did.
    static func withDesktopVaultsFirst(_ relays: [String], vaults: [String]) -> [String] {
        let missing = vaults.filter { !relays.contains($0) }
        return missing + relays
    }
}
