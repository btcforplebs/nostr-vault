import Foundation

/// Relay environment configuration — no Combine, no SwiftUI.
/// Portable: same key-value config structure applies on Android
/// (loaded via Properties / BuildConfig instead of .env).
enum RelayConfiguration {

    /// Top-level subdirectories created under the relay data root.
    static let dataSubdirs = ["data", "blossom", "cache", "db"]

    /// Individual database subdirectories under db/.
    static let dbSubdirs = ["private", "chat", "outbox", "inbox", "blossom"]

    /// Create all required relay directories under the given root.
    static func ensureDirectories(under root: URL) {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for sub in dataSubdirs {
            try? FileManager.default.createDirectory(
                at: root.appendingPathComponent(sub),
                withIntermediateDirectories: true
            )
        }
        for db in dbSubdirs {
            try? FileManager.default.createDirectory(
                at: root.appendingPathComponent("db/\(db)"),
                withIntermediateDirectories: true
            )
        }
    }

    /// Writes the import seed relay list the relay reads at start. This is the
    /// only writer of that file: the user's own list, exactly as configured.
    /// The Mac relay is deliberately not merged in here — the relay adds it
    /// itself from MAC_RELAY_URL (outbox as a seed relay, /inbox as an inbox
    /// relay). Writers that disagreed about including it used to make the Mac
    /// drop out after a settings save, and a merged list read back by
    /// ConfigService.loadRelayLists leaked the Mac into the user's own list.
    /// `alsoFrom`: extra relays for this one import only (setup's read of
    /// the person's own servers). The next relay start rewrites the file
    /// from the saved list, so they are never kept.
    static func writeImportSeedRelays(config: HavenConfig, under root: URL, alsoFrom: [String] = []) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        if let data = try? encoder.encode(RelayCheck.importSeeds(fixed: config.vaultSeedRelays, own: alsoFrom)) {
            try? data.write(to: root.appendingPathComponent(config.importSeedRelaysFile))
        }
    }

    /// The Mac relay URL handed to the relay, or "" when there is none. iOS
    /// only: the Mac is the relay being pointed at, never a client of itself.
    /// Keeps a plain ws:// (or http://) Mac as ws:// — a Mac on the LAN often
    /// has no TLS, and the old sync service honoured that; anything else is wss://.
    static func macRelayURL(config: HavenConfig) -> String {
        #if os(iOS)
        return macRelayURL(config: config, mesh: macMeshRelay)
        #else
        return ""
        #endif
    }

    /// DESKTOP_VAULT_URLS: the HTTPS desktop Vaults besides the one
    /// MAC_RELAY_URL reaches (DesktopVaultsLogic.envList). iOS only, like
    /// MAC_RELAY_URL.
    static func desktopVaultURLs(config: HavenConfig) -> String {
        #if os(iOS)
        return DesktopVaultsLogic.envList(config.desktopVaultsInEffect, slot: macRelayURL(config: config, mesh: macMeshRelay),
                                          typed: config.macRelayURLInEffect)
        #else
        return ""
        #endif
    }

    /// A desktop Vault reached over the mesh, dialed through FIPS: `url` is
    /// the local `ws://127.0.0.1:<port>/<token>` that reaches it. The first
    /// mesh Vault in Desktop Vaults order that answered (Desktop Vaults P3,
    /// §2.2 rule 3; it was the one Mac typed as an npub). Set before the
    /// relay starts (RelayProcessManager), nil when there is none or the dial
    /// failed. Never log `url`: the token keeps other apps on the phone out.
    struct MacMeshRelay: Equatable {
        let npub: String
        let url: String
    }

    static var macMeshRelay: MacMeshRelay?

    /// A mesh Vault the background dial reached after a wss start
    /// (DesktopVaultsLogic.MeshDial.afterStart): the restart it asks for
    /// takes it as `macMeshRelay` instead of dialing again.
    static var pendingMeshRelay: MacMeshRelay?

    /// After the restart the background dial asked for (Tron F1 on #2506):
    /// a hand-over that start didn't take is dropped, so a later unrelated
    /// start never takes a mesh address that may have died since. One the
    /// dial didn't leave is not touched.
    static func droppingUnusedHandOver(_ asked: MacMeshRelay) {
        if pendingMeshRelay == asked { pendingMeshRelay = nil }
    }

    /// `mesh` when it is one of the Vault list's mesh Vaults (a dial left
    /// from before a list change is not), else nil.
    static func dialedVault(config: HavenConfig, mesh: MacMeshRelay?) -> MacMeshRelay? {
        guard let mesh, config.desktopVaultMeshNpubs.contains(mesh.npub) else { return nil }
        return mesh
    }

    /// macRelayURL(config:) without the platform check. A dialed mesh Vault
    /// comes first (mesh before wss, §2.2); else a slot holding a mesh npub
    /// gives "" until it has been dialed, and a web slot its address.
    static func macRelayURL(config: HavenConfig, mesh: MacMeshRelay?) -> String {
        if let mesh = dialedVault(config: config, mesh: mesh) { return mesh.url }
        if config.macRelayMeshNpub != nil { return "" }
        let base = config.macRelayNormalizedBase
        guard !base.isEmpty else { return "" }
        let typed = config.macRelayURLInEffect.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let plain = typed.hasPrefix("ws://") || typed.hasPrefix("http://")
        return (plain ? "ws://" : "wss://") + base
    }

    /// A copy refreshes its heartbeat every 20 s (macsync.go); one silent for
    /// 90 s died with its relay and is retried on the next start.
    static let macSyncStaleAfter: TimeInterval = 90

    /// The Mac copy is running now, not a "running" left by a relay that died.
    static func macSyncIsLive(_ status: MacSyncStatus?, now: Date) -> Bool {
        guard let status, status.state == "running",
              let beat = status.updatedAt ?? status.startedAt else { return false }
        return now.timeIntervalSince1970 - TimeInterval(beat) <= macSyncStaleAfter
    }

    /// The FIPS engine must stay up in the background: the Mac is reached
    /// over the mesh and its copy is still running.
    static func macSyncNeedsMesh(mesh: MacMeshRelay?, status: MacSyncStatus?, now: Date) -> Bool {
        guard let mesh else { return false }
        return macSyncIsLive(status, now: now) && status?.macURL.map(macRelayBaseForStatus) == macRelayBaseForStatus(mesh.url)
    }

    /// haven-go records the Mac URL with trailing slashes trimmed (macRelayBase).
    private static func macRelayBaseForStatus(_ url: String) -> String {
        var url = url.trimmingCharacters(in: .whitespacesAndNewlines)
        while url.hasSuffix("/") { url.removeLast() }
        return url
    }

    /// The status file is for this Mac address (haven-go trims trailing slashes).
    static func macSyncStatus(_ status: MacSyncStatus?, isFor macURL: String) -> Bool {
        guard let recorded = status?.macURL, !macURL.isEmpty else { return false }
        return macRelayBaseForStatus(recorded) == macRelayBaseForStatus(macURL)
    }

    /// The dashboard's one line for the Mac row. Only a copy from the Mac set
    /// now counts (a status left by another Mac says nothing about this one),
    /// and a copy that failed or stopped says so: it used to read "Last
    /// synced 2 min ago" for a Mac that was never reached. `relative` formats
    /// the finish time.
    static func macSyncRowDetail(_ status: MacSyncStatus?, macURL: String, relative: (Date) -> String) -> String {
        let url = macURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return "Not set up. A desktop vault keeps a copy that's always on." }
        guard let status, macSyncStatus(status, isFor: url) else { return "Set up. Not synced yet." }
        let when = (status.finishedAt ?? 0) > 0
            ? relative(Date(timeIntervalSince1970: TimeInterval(status.finishedAt ?? 0)))
            : nil
        switch status.state {
        case "running":
            return "Copying from your desktop vault now."
        case "done":
            return when.map { "Copied from your desktop vault \($0)." } ?? "Set up. Not synced yet."
        case "incomplete":
            return when.map { "Last copy didn't finish (\($0)). It tries again next time the app starts." }
                ?? "Last copy didn't finish. It tries again next time the app starts."
        case "failed":
            return when.map { "Couldn't reach your desktop vault (\($0)). It tries again next time the app starts." }
                ?? "Couldn't reach your desktop vault. It tries again next time the app starts."
        default:
            return "Set up. Not synced yet."
        }
    }

    /// What the Mac sync card says once a copy has ended: "Done" with what was
    /// copied, or the reason it stopped. `checked` is the formatted finish time.
    static func macSyncSummary(_ status: MacSyncStatus, checked: String?) -> (headline: String, detail: String) {
        let posts = status.posts ?? 0, mentions = status.mentions ?? 0
        let missing = status.missing ?? 0
        let reason = (status.error ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var parts: [String] = []
        parts.append(posts + mentions == 0
            ? "Nothing new to copy: this phone already had it."
            : "Copied \(posts.formatted()) posts and \(mentions.formatted()) mentions.")
        let headline: String
        switch status.state {
        case "done":
            headline = missing < 0 ? "Done (this vault can't be checked)" : "Done · nothing missing"
        case "incomplete" where reason.isEmpty && missing > 0:
            // Finished cleanly, but a few events the phone won't store remain.
            headline = "Done · \(missing.formatted()) couldn't be copied"
            parts.append("It tries those again once a day.")
        case "incomplete":
            headline = missing > 0 ? "Stopped · \(missing.formatted()) still missing" : "Copy didn't finish"
            if !reason.isEmpty { parts.append("Reason: \(reason).") }
            parts.append("It tries again next time the app starts.")
        case "failed":
            headline = "Couldn't copy from your desktop vault"
            parts = ["Reason: \(reason.isEmpty ? "none was recorded" : reason).", "It tries again next time the app starts."]
        default:
            headline = status.state ?? "Unknown"
        }
        if missing < 0 {
            parts.append("Your desktop vault's relay is too old to compare lists, so it was copied page by page.")
        }
        if let checked { parts.append("Checked \(checked).") }
        return (headline, parts.joined(separator: " "))
    }

    /// Result of the relay's one-time full-history copy from the Mac relay and
    /// its missing-events check, as written by haven-go (macsync.go) to
    /// mac_sync_status.json. Every field is optional so a file from an older or
    /// newer relay still decodes.
    struct MacSyncStatus: Decodable {
        var macURL: String?
        var state: String?     // running | done | incomplete | failed
        var method: String?    // negentropy | paged
        var posts: Int?
        var mentions: Int?
        var missing: Int?      // -1: not measurable (paged fallback)
        var error: String?
        var startedAt: Int64?
        var updatedAt: Int64?  // heartbeat while running
        var finishedAt: Int64?

        enum CodingKeys: String, CodingKey {
            case macURL = "mac_url", state, method, posts, mentions, missing, error
            case startedAt = "started_at", updatedAt = "updated_at", finishedAt = "finished_at"
        }
    }

    /// One desktop Vault's own status file (haven-go macSyncStatusFile), for
    /// the relay URL it was handed (`wss://<base>`).
    static func macSyncStatus(under root: URL, vaultURL: String) -> MacSyncStatus? {
        let name = DesktopVaultsLogic.statusFileName(base: vaultURL)
        guard let data = try? Data(contentsOf: root.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(MacSyncStatus.self, from: data)
    }

    static func macSyncStatus(under root: URL) -> MacSyncStatus? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("mac_sync_status.json")) else { return nil }
        return try? JSONDecoder().decode(MacSyncStatus.self, from: data)
    }

    /// The union of every account's notification preferences, as event kinds
    /// (see NotificationPolicy.notifyKinds). Read by the relay at start, so a
    /// preference change reaches its catch-up summary on the next relay start;
    /// individual notifications are filtered client-side and change immediately.
    static func notifyKinds(config: HavenConfig) -> [Int] {
        // An account with no stored entry uses NotificationPreferences()'s
        // defaults everywhere else, so it has to count here too — otherwise a
        // user who never opened the notification settings has no entries at all
        // and this would report "notify for nothing".
        var accounts: [String] = [config.ownerNpub]
        accounts.append(contentsOf: config.whitelistedNpubs.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        })
        let prefs = Set(accounts.filter { !$0.isEmpty }).map {
            config.notificationPrefsPerAccount[$0] ?? NotificationPreferences()
        }
        // With phone notifications off, DMs are still marked: the in-app banner
        // shows them while the app is open (see NotificationPolicy.allowsWithPushOff).
        guard config.enablePushNotifications else {
            return NotificationPolicy.notifyKinds(
                mentionsOrReplies: false,
                dms: prefs.contains { $0.dms },
                zaps: false,
                reactions: false,
                reposts: false
            )
        }
        return NotificationPolicy.notifyKinds(
            mentionsOrReplies: prefs.contains { $0.mentions || $0.replies },
            dms: prefs.contains { $0.dms },
            zaps: prefs.contains { $0.zaps },
            reactions: !config.zapsOnlyMode && prefs.contains { $0.reactions },
            reposts: prefs.contains { $0.reposts }
        )
    }

    /// Everything the relay reads when it starts: its environment plus the
    /// list files written beside it. Two configs with equal inputs run an
    /// identical relay, so this is what decides whether a saved settings
    /// change needs a restart. The blocklist is deliberately absent: it
    /// reaches a running relay live through UpdateBlacklistC.
    struct LaunchInputs: Equatable {
        let env: [String: String]
        let importSeedRelays: [String]
        let blastrRelays: [String]
        let dmRelays: [String]
        let whitelistedNpubs: [String]
        let privateReaderNpubs: [String]
        /// Every other account's own Follow Distance (account_reach.json).
        let accountReach: [String: AccountReach]
    }

    /// True when `next` differs from `running` in the relay lists alone
    /// (seed, broadcast, DM): the running relay reloads them from their files
    /// (ReloadRelayListsC) instead of a stop and start. Built with the
    /// memberwise init, so a new launch input can't be skipped here by mistake.
    static func onlyListsDiffer(from running: LaunchInputs, to next: LaunchInputs) -> Bool {
        guard running != next else { return false }
        let listsOnly = LaunchInputs(
            env: running.env, importSeedRelays: next.importSeedRelays, blastrRelays: next.blastrRelays,
            dmRelays: next.dmRelays, whitelistedNpubs: running.whitelistedNpubs,
            privateReaderNpubs: running.privateReaderNpubs, accountReach: running.accountReach)
        return listsOnly == next
    }

    /// The DM relay list file the relay reads (DM_RELAYS_FILE).
    static let dmRelaysFile = "relays_dm.json"

    /// Writes the three list files a running relay reloads (seed, broadcast,
    /// DM), as a start writes them. A start and a live reload share this, so
    /// the two can't drift apart. Every file is attempted; throws the first
    /// failure after that, so a reload can fall back to a restart.
    static func writeReloadableListFiles(config: HavenConfig, inputs: LaunchInputs, under root: URL,
                                         alsoFrom: [String] = [], skipping: [String] = []) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        let files: [(String, [String])] = [
            (config.importSeedRelaysFile, RelayCheck.importSeeds(fixed: inputs.importSeedRelays, own: alsoFrom, skipping: skipping)),
            (config.blastrRelaysFile, inputs.blastrRelays),
            (dmRelaysFile, inputs.dmRelays),
        ]
        var failure: Error?
        for (name, list) in files {
            do { try encoder.encode(list).write(to: root.appendingPathComponent(name)) } catch { failure = failure ?? error }
        }
        if let failure { throw failure }
    }

    static func launchInputs(config: HavenConfig, relayDataDir: URL) -> LaunchInputs {
        LaunchInputs(
            env: generateEnvDictionary(config: config, relayDataDir: relayDataDir),
            importSeedRelays: config.vaultSeedRelays,
            blastrRelays: blastrRelays(config: config, mesh: {
                #if os(iOS)
                return macMeshRelay
                #else
                return nil
                #endif
            }()),
            dmRelays: config.dmRelays,
            // Every account, watch-only included (vaultWhitelistNpubs).
            whitelistedNpubs: config.vaultWhitelistNpubs,
            // Accounts with a key or signer here (vaultPrivateReaderNpubs).
            privateReaderNpubs: config.vaultPrivateReaderNpubs,
            accountReach: config.relayAccountReach
        )
    }

    /// A mesh dial's local address (`ws://127.0.0.1:<port>/<hex token>`,
    /// see MacMeshRelay). It lives for one app session: the next dial gets a
    /// new port and token, so a saved copy is a dead relay.
    static func isMeshAddress(_ relay: String) -> Bool {
        guard let url = URL(string: relay.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "ws", url.host == "127.0.0.1", url.port != nil else { return false }
        let parts = url.path.split(separator: "/")
        guard parts.count == 1, let token = parts.first, token.count >= 16 else { return false }
        return token.allSatisfy { $0.isHexDigit }
    }

    /// `relays` without saved mesh addresses. relays_blastr.json carries this
    /// session's Mac address for the relay, and ConfigService read it back as
    /// one of the owner's own broadcast relays: one more dead entry per launch
    /// (eight on the 12 mini by 2026-10-21), and every post said no relay had
    /// confirmed it.
    static func droppingMeshAddresses(_ relays: [String]) -> [String] {
        relays.filter { !isMeshAddress($0) }
    }

    /// The broadcast list the relay writes to: a Mac on the mesh goes first,
    /// as a Mac with a URL does (HavenConfig.activeBlastrRelays), so the
    /// phone's notes reach it.
    ///
    /// The Mac's address is marked second-hand (`?pulled=1`): the Mac stores
    /// the phone's note and does not blast it again; the phone already did
    /// (haven-go isSecondHandConn, device sync map §4.5).
    /// The direct broadcast list for an event by `author` (#3939, Tron M2):
    /// the owner's events (and anyone else's on the owner) as below; another
    /// account's go to its own write relays, never the owner's. A dialed mesh
    /// Vault still goes first: it is the owner's own device, never public.
    /// The relay's own blastr files stay the owner's (`launchInputs`).
    static func blastrRelays(config: HavenConfig, mesh: MacMeshRelay?, author: String) -> [String] {
        let account = config.broadcastAccount(forAuthor: author)
        guard !config.isOwnerRelayAccount(account) else { return blastrRelays(config: config, mesh: mesh) }
        var relays = droppingMeshAddresses(config.blastrRelays(forAccount: account))
        if let mesh = dialedVault(config: config, mesh: mesh) {
            let marked = PulledInjection.url(mesh.url)?.absoluteString ?? mesh.url
            if !relays.contains(marked) { relays.insert(marked, at: 0) }
        }
        return relays
    }

    static func blastrRelays(config: HavenConfig, mesh: MacMeshRelay?) -> [String] {
        var relays = droppingMeshAddresses(config.activeBlastrRelays)
        if let mesh = dialedVault(config: config, mesh: mesh) {
            let marked = PulledInjection.url(mesh.url)?.absoluteString ?? mesh.url
            if !relays.contains(marked) { relays.insert(marked, at: 0) }
        }
        return relays
    }

    /// The Go relay's soft memory limit on a phone or a Mac, from its RAM: a quarter,
    /// between 256 MiB and 3 GiB. Go's flat 256 MiB phone default
    /// (haven-go config.go) is a limit a populated vault's live heap reaches,
    /// and then the collector runs back to back: on Logen's iPhone 18 Pro
    /// (2026-10-21, build 39) 69% of all CPU samples were Go GC mark workers
    /// with almost no other Go work, ~420% CPU, thermal state Serious.
    ///
    /// A phone stops at 768 MiB, not 3 GiB: the Go heap and the app's own
    /// memory share one jetsam budget, and with GOGC 100 nothing pushes Go
    /// back until the limit, so on a 12 GB phone Go could reach 2-3 GiB
    /// beside the app (memory hunt 2026-12-17, 132 crash). 768 MiB is still
    /// three times the 256 MiB that ran the collector back to back.
    static func goMemLimitMB(physicalMemory: UInt64, phone: Bool = runsOnPhone) -> Int {
        let quarter = Int(physicalMemory / 4 / (1 << 20))
        return min(max(quarter, 256), phone ? phoneGoMemCapMB : 3072)
    }

    /// The most the Go relay's soft memory limit reaches on a phone.
    static let phoneGoMemCapMB = 768

    static var runsOnPhone: Bool {
        #if os(iOS)
        return true
        #else
        return false
        #endif
    }

    /// Build the full environment dictionary from a HavenConfig.
    /// `relayDataDir` is passed explicitly so this function has no
    /// dependency on ConfigService.shared.
    static func generateEnvDictionary(config: HavenConfig, relayDataDir: URL) -> [String: String] {
        let cleanNpub = config.ownerNpub.trimmingCharacters(in: .whitespacesAndNewlines)
            .filter { "abcdefghijklmnopqrstuvwxyz0123456789".contains($0.lowercased()) }

        #if os(iOS)
        let enableTLS = "1"
        let relayBindAddress = "127.0.0.1"
        #else
        let enableTLS = "0"
        let relayBindAddress = "0.0.0.0"
        #endif
        // Haven's mesh door: mesh visitors (iPhone kiosk, the Mac's
        // strangers) go here, never to the relay port. It listens only
        // while the host has SetMeshServingC(1).
        let meshPlainPort = String(config.meshPlainPort)

        #if os(macOS)
        let webDomainProof = MeshKeySigner.domainProofJSON(domain: config.webDomainForOwnDevices)
        #else
        let webDomainProof = ""
        #endif
        var env: [String: String] = [
            "OWNER_NPUB": cleanNpub,
            "RELAY_URL": config.relayURL,
            // The Mac's own public https host signed with its mesh key, for
            // the owner's other devices over the mesh only (multi-Mac rules
            // §3.3). Phones never serve the web; the engine drops anything
            // that isn't this vault's own key naming a public name.
            "WEB_DOMAIN_PROOF": webDomainProof,
            "RELAY_PORT": String(config.relayPort),
            "RELAY_BIND_ADDRESS": relayBindAddress,
            "DB_ENGINE": config.dbEngine,
            "LMDB_MAPSIZE": "0",
            "DATABASE_PATH": relayDataDir.appendingPathComponent("data").standardized.path + "/",
            "BLOSSOM_PATH": relayDataDir.appendingPathComponent(config.blossomPath).standardized.path + "/",
            "HAVEN_LOG_LEVEL": config.logLevel,
            "LOG_FORMAT": "$$host $$remote_addr - $$remote_user [$$time_local] \"$$request\" $$status $$body_bytes_sent \"$$http_referer\" \"$$http_user_agent\" \"$$upstream_addr\"",
            "TZ": "UTC",

            // Whitelisted Npubs
            "WHITELISTED_NPUBS_FILE": config.whitelistedNpubsFile,
            // Who reads /private, list history and unposted blobs
            "PRIVATE_READER_NPUBS_FILE": HavenConfig.privateReaderNpubsFile,

            // Blacklisted Npubs
            "BLACKLISTED_NPUBS_FILE": config.blacklistedNpubsFile,
            // Each account's own Follow Distance; the relay has no default path for it.
            "ACCOUNT_REACH_FILE": HavenConfig.accountReachFile,

            // Private Relay
            "PRIVATE_RELAY_NAME": config.privateRelayName,
            "PRIVATE_RELAY_NPUB": config.ownerNpub,
            "PRIVATE_RELAY_DESCRIPTION": config.privateRelayDescription,
            "PRIVATE_RELAY_ICON": config.privateRelayIcon,
            "PRIVATE_RELAY_EVENT_IP_LIMITER_TOKENS_PER_INTERVAL": "50",
            "PRIVATE_RELAY_EVENT_IP_LIMITER_INTERVAL": "1",
            "PRIVATE_RELAY_EVENT_IP_LIMITER_MAX_TOKENS": "100",
            "PRIVATE_RELAY_ALLOW_EMPTY_FILTERS": "true",
            "PRIVATE_RELAY_ALLOW_COMPLEX_FILTERS": "true",
            "PRIVATE_RELAY_CONNECTION_RATE_LIMITER_TOKENS_PER_INTERVAL": "3",
            "PRIVATE_RELAY_CONNECTION_RATE_LIMITER_INTERVAL": "5",
            "PRIVATE_RELAY_CONNECTION_RATE_LIMITER_MAX_TOKENS": "9",

            // Chat Relay
            "CHAT_RELAY_NAME": config.chatRelayName,
            "CHAT_RELAY_NPUB": config.ownerNpub,
            "CHAT_RELAY_DESCRIPTION": config.chatRelayDescription,
            "CHAT_RELAY_ICON": config.chatRelayIcon,
            "CHAT_RELAY_WOT_DEPTH": String(RelayAccessLimits.clampedFollowDistance(config.chatRelayWotDepth)),
            "CHAT_RELAY_WOT_REFRESH_INTERVAL_HOURS": String(config.chatRelayWotRefreshHours),
            "WOT_REFRESH_INTERVAL": config.wotRefreshInterval,
            // Clamped to what the screen can show. The relay runs level 0 as a
            // public relay, so a stored 0 must never reach it while Who Can
            // Reach You reads "Only you".
            "WOT_DEPTH": String(RelayAccessLimits.clampedFollowDistance(config.chatRelayWotDepth)),
            "WOT_MINIMUM_FOLLOWERS": String(config.chatRelayMinFollowers),
            "CHAT_RELAY_MINIMUM_FOLLOWERS": String(config.chatRelayMinFollowers),
            "CHAT_RELAY_EVENT_IP_LIMITER_TOKENS_PER_INTERVAL": "50",
            "CHAT_RELAY_EVENT_IP_LIMITER_INTERVAL": "1",
            "CHAT_RELAY_EVENT_IP_LIMITER_MAX_TOKENS": "100",
            "CHAT_RELAY_ALLOW_EMPTY_FILTERS": "true",
            "CHAT_RELAY_ALLOW_COMPLEX_FILTERS": "false",
            "CHAT_RELAY_CONNECTION_RATE_LIMITER_TOKENS_PER_INTERVAL": "3",
            "CHAT_RELAY_CONNECTION_RATE_LIMITER_INTERVAL": "3",
            "CHAT_RELAY_CONNECTION_RATE_LIMITER_MAX_TOKENS": "9",

            // Outbox Relay
            "OUTBOX_RELAY_NAME": config.outboxRelayName,
            "OUTBOX_RELAY_NPUB": config.ownerNpub,
            "OUTBOX_RELAY_DESCRIPTION": config.outboxRelayDescription,
            "OUTBOX_RELAY_ICON": config.outboxRelayIcon,
            "OUTBOX_MAX_EVENTS_PER_MINUTE": String(config.outboxMaxEventsPerMinute),
            "OUTBOX_MAX_CONNECTIONS_PER_MINUTE": String(config.outboxMaxConnectionsPerMinute),
            "OUTBOX_RELAY_EVENT_IP_LIMITER_TOKENS_PER_INTERVAL": "10",
            "OUTBOX_RELAY_EVENT_IP_LIMITER_INTERVAL": "60",
            "OUTBOX_RELAY_EVENT_IP_LIMITER_MAX_TOKENS": "100",
            "OUTBOX_RELAY_ALLOW_EMPTY_FILTERS": "true",
            "OUTBOX_RELAY_ALLOW_COMPLEX_FILTERS": "false",
            "OUTBOX_RELAY_CONNECTION_RATE_LIMITER_TOKENS_PER_INTERVAL": "3",
            "OUTBOX_RELAY_CONNECTION_RATE_LIMITER_INTERVAL": "1",
            "OUTBOX_RELAY_CONNECTION_RATE_LIMITER_MAX_TOKENS": "9",

            // Inbox Relay
            "INBOX_RELAY_NAME": config.inboxRelayName,
            "INBOX_RELAY_NPUB": config.ownerNpub,
            "INBOX_RELAY_DESCRIPTION": config.inboxRelayDescription,
            "INBOX_RELAY_ICON": config.inboxRelayIcon,
            // Low data: at least an hour between pulls (NV 3.5 media engine E7).
            "INBOX_PULL_INTERVAL_SECONDS": String(MediaPolicy.inboxPullSeconds(configured: config.inboxPullIntervalSeconds,
                                                                              lowData: LowDataNow.isOn)),
            "NOTIFY_KINDS": notifyKinds(config: config).map(String.init).joined(separator: ","),
            "INBOX_RELAY_EVENT_IP_LIMITER_TOKENS_PER_INTERVAL": "10",
            "INBOX_RELAY_EVENT_IP_LIMITER_INTERVAL": "1",
            "INBOX_RELAY_EVENT_IP_LIMITER_MAX_TOKENS": "20",
            "INBOX_RELAY_ALLOW_EMPTY_FILTERS": "true",
            "INBOX_RELAY_ALLOW_COMPLEX_FILTERS": "false",
            "INBOX_RELAY_CONNECTION_RATE_LIMITER_TOKENS_PER_INTERVAL": "3",
            "INBOX_RELAY_CONNECTION_RATE_LIMITER_INTERVAL": "1",
            "INBOX_RELAY_CONNECTION_RATE_LIMITER_MAX_TOKENS": "9",

            // Import
            "IMPORT_START_DATE": config.importStartDate,
            "IMPORT_SEED_RELAYS_FILE": config.importSeedRelaysFile,
            "IMPORT_QUERY_INTERVAL_SECONDS": "600",
            "IMPORT_TAGGED_NOTES_FETCH_TIMEOUT_SECONDS": "600",

            // DM Relays
            "DM_RELAYS_FILE": dmRelaysFile,

            // Mac relay: synced like any other relay, plus a one-time full-history copy
            "MAC_RELAY_URL": macRelayURL(config: config),
            // Every other HTTPS desktop Vault. Always set, "" when there is
            // none: the engine never clears a host env key.
            "DESKTOP_VAULT_URLS": desktopVaultURLs(config: config),

            // Backup
            "BACKUP_PROVIDER": config.backupProvider,
            "BACKUP_INTERVAL_HOURS": String(config.backupIntervalHours),
            "S3_ACCESS_KEY_ID": config.s3AccessKeyId,
            "S3_SECRET_KEY": config.s3SecretKey,
            "S3_ENDPOINT": config.s3Endpoint,
            "S3_REGION": config.s3Region,
            "S3_BUCKET_NAME": config.s3BucketName,

            // Blastr
            "BLASTR_RELAYS_FILE": config.blastrRelaysFile,

            // WoT
            "WOT_FETCH_TIMEOUT_SECONDS": "60",

            // TLS
            "HAVEN_ENABLE_TLS": enableTLS,
            "HAVEN_MESH_PLAIN_PORT": meshPlainPort,
        ]
        #if os(iOS)
        // The relay port is TLS here; own devices on the mesh send plain
        // HTTP, so kiosk mode hands them this port instead (open while sharing).
        env["HAVEN_MESH_OWN_PORT"] = String(config.meshOwnPort)
        #endif
        // Phone and Mac alike: the Mac had Go's flat 1 GiB, and an 8 GB Mac
        // (.99, 2026-11-11, 3.2.1) ran the collector on every core at 450%.
        env["GO_MEM_LIMIT_MB"] = String(goMemLimitMB(physicalMemory: ProcessInfo.processInfo.physicalMemory))
        return env
    }

    /// Relays the app sends an event it just posted to, alongside handing it
    /// to this device's relay.
    ///
    /// The local relay blasts what it stores, but only once, from a background
    /// goroutine with nothing queued: if iOS suspends the app before that
    /// finishes, the event never leaves the vault. On 2026-10-04 two replies
    /// reached the vault and the replied-to author's inbox and nothing else,
    /// so they never showed on another device's feed. Replaceable events
    /// (profiles, relay lists) never trigger that blast at all. So every event
    /// goes out from the app as well; relays drop the duplicate by id.
    ///
    /// A kind 10050 also goes to the DM relays it names, where senders look
    /// for it.
    ///
    /// A kind 10063 also goes to every write relay in the owner's 10002 and
    /// to purplepag.es, where readers look for it. On 2026-10-22 four lists
    /// in a row each landed on one relay only, so a reader asking another
    /// relay saw an older list. `ownerWriteRelays`: the author's 10002 write
    /// relays; only wss, never this machine.
    static func directBroadcastRelays(kind: Int, tags: [[String]], blastrRelays: [String],
                                      ownerWriteRelays: [String] = []) -> [String] {
        var relays = blastrRelays.isEmpty ? fallbackBroadcastRelays : blastrRelays
        if kind == 10050 {
            for tag in tags where tag.count >= 2 && tag[0] == "relay" && !relays.contains(tag[1]) {
                relays.append(tag[1])
            }
        }
        // A kind 0 widens the same way, to the profile indexers: on
        // 2026-12-15 a lud16 change reached purplepag.es but not
        // relay.primal.net, so readers there saw the old address.
        let indexers: [String] = kind == 10063 ? [serverListIndexerRelay] : kind == 0 ? profileIndexerRelays : []
        if !indexers.isEmpty {
            func key(_ url: String) -> String {
                var k = url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                while k.hasSuffix("/") { k.removeLast() }
                return k
            }
            var seen = Set(relays.map(key))
            for relay in ownerWriteRelays + indexers {
                let url = relay.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let parsed = URL(string: url), parsed.scheme?.lowercased() == "wss",
                      let host = parsed.host?.lowercased(),
                      host != "localhost", host != "127.0.0.1", host != "0.0.0.0", host != "::1",
                      seen.insert(key(url)).inserted else { continue }
                relays.append(url)
            }
        }
        return relays
    }

    /// The indexer relay every 10063 is also sent to (and read from).
    static let serverListIndexerRelay = "wss://purplepag.es"

    /// The profile indexers every kind 0 of the owner's is also sent to, and
    /// that Edit Profile and the lightning address card read the newest kind 0
    /// from, so a save can't sit on one relay while another serves the old one.
    static let profileIndexerRelays = ["wss://purplepag.es", "wss://relay.primal.net"]

    /// Where the newest kind 0 of `pubkey` is looked up before an edit: the
    /// owner's own relays (outbox and 10002) and the profile indexers.
    static func profileLookupRelays(ownerRelays: [String]) -> [String] {
        var out: [String] = []
        for relay in ownerRelays + profileIndexerRelays where !out.contains(relay) { out.append(relay) }
        return out
    }

    /// The NIP-65 relay list for a new account whose relay is this device.
    ///
    /// The device's own relay can't be reached from outside, so it is not
    /// advertised; the public relays every event is broadcast to are, which is
    /// where other clients will actually find this account's notes. No marker,
    /// so each is both read and write. Loopback and non-wss entries are left out.
    static func newAccountRelayListTags(broadcastRelays: [String]) -> [[String]] {
        var seen = Set<String>()
        var tags: [[String]] = []
        for relay in broadcastRelays {
            let url = relay.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let parsed = URL(string: url), parsed.scheme == "wss",
                  let host = parsed.host?.lowercased(),
                  host != "localhost", host != "127.0.0.1", host != "0.0.0.0", host != "::1",
                  seen.insert(url).inserted else { continue }
            tags.append(["r", url])
        }
        return tags
    }

    /// Where events go when no blastr relays are configured.
    static let fallbackBroadcastRelays = HavenConfig.fallbackWriteRelays

    /// Format an environment dictionary as a .env file string.
    static func formatEnvFile(from envDict: [String: String]) -> String {
        var content = ""
        for (key, value) in envDict.sorted(by: { $0.key < $1.key }) {
            if value.contains(" ") || value.contains("\"") {
                let escapedValue = value.replacingOccurrences(of: "\"", with: "\\\"")
                content += "\(key)=\"\(escapedValue)\"\n"
            } else if value.isEmpty {
                content += "\(key)=\"\"\n"
            } else {
                content += "\(key)=\(value)\n"
            }
        }
        return content
    }
}

/// Turns the per-relay `OK` replies for one broadcast into a single answer:
/// accepted as soon as one relay takes the event, refused only once every
/// relay has answered without taking it (a refusal, a timeout, or no
/// connection). Used to show "Posted" only when the post really landed.
struct BroadcastTally {
    enum Outcome: Equatable { case accepted, refused }

    let relayCount: Int
    private var answered: Set<String> = []
    private(set) var outcome: Outcome?

    init(relayCount: Int) {
        self.relayCount = relayCount
        if relayCount == 0 { outcome = .refused }
    }

    /// Records one relay's answer and returns the outcome the first time it
    /// is decided, `nil` otherwise. Later answers never change it.
    mutating func record(relay: String, success: Bool, message: String) -> Outcome? {
        guard outcome == nil, answered.insert(relay).inserted else { return nil }
        // NIP-01: a relay that already holds the event may say so with
        // ok=false. The event is there, which is what the user cares about.
        if success || message.lowercased().hasPrefix("duplicate:") {
            outcome = .accepted
            return .accepted
        }
        if answered.count >= relayCount {
            outcome = .refused
            return .refused
        }
        return nil
    }
}
