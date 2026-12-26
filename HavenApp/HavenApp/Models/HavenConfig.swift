import Foundation

struct HavenConfig: Codable, Equatable {
    var ownerNpub: String = ""
    var relayURL: String = ""
    var relayPort: Int = 3355
    /// Loopback port the FIPS mesh tunnel forwards to: plain HTTP, blob
    /// GET/HEAD only, so mesh peers never reach the relay itself (NIP-F1).
    var meshPlainPort: Int { relayPort + 1 }
    /// The relay in full as plain HTTP for the owner's own devices on the
    /// mesh (iOS only: the relay port there is TLS, and the mesh splices
    /// plain HTTP). Open only while kiosk mode shares.
    var meshOwnPort: Int { relayPort + 2 }
    var dbEngine: String = "badger"
    var blossomPath: String = "blossom/"
    var logLevel: String = "INFO"
    var launchAtLogin: Bool = false
    var autoStartRelay: Bool = true
    var hasCompletedSetup: Bool = false
    var hasSeenWelcome: Bool = false
    var hasAcceptedToS: Bool = false
    var setupMode: String = "full" // "full", "browse", or "newuser"
    var defaultFeedMode: String = "FOLLOWING" // "FOLLOWING", "POPULAR", etc.
    var hasCompletedInitialImport: Bool = false // Browse mode: tracks if first background import has run
    var autoplayVideos: Bool = true
    /// Other people's media is kept a week, then cleared. Older builds had a
    /// switch to turn the cache off, a Keep Media For picker and a profile
    /// picture prefetch switch; they are gone (media settings trim,
    /// 2026-11-12). Their saved values are not read, so the first save after
    /// launch drops them from config.json.
    static let mediaKeepDays = 7
    // Settings > Privacy. Both reach a third party with a request signed by your key, so both start off.
    var vertexLookups: Bool = false // Ask Vertex (relay.vertexlab.io) for follower counts when a profile opens
    var fanfaresAutoCheck: Bool = false // Ask Fanfares for a gated article's key when it shows, not only on a tap
    var ownerNcryptsec: String = "" // NIP-49 encrypted private key
    var ownerNsec: String = "" // Deprecated: kept for migration purposes only
    var showReplies: Bool = true // Added to toggle visibility of replies in feed
    /// Set once replies were turned back on after the "condensed" loop
    /// (11/14) kept switching them off. New installs start with it set.
    var repliesBackOnV1: Bool = true
    var themeColor: String = "orange"
    var autoLoadNewPosts: Bool = false
    var showReposts: Bool = true
    /// Following also asks Primal, Snort and btcforplebs for the follows with
    /// no relay list. On by default (Logen 2026-12-11); Settings > Feed turns
    /// it off. Nil reads as off where it is used, so it is never left nil.
    var followingPublicRelays: Bool? = true
    /// Set once the public-relays switch was turned on for everyone
    /// (2026-12-11). New installs start with it set.
    var followingPublicRelaysOnV1: Bool = true
    /// OLED black is the only appearance now — the Appearance toggle that drove
    /// this is gone. Kept as a stored property so existing configs still decode;
    /// the decoder forces it true regardless of what was saved.
    var useOLED: Bool = true
    var textSizeScale: Double = 1.0
    /// Settings › Appearance › Mode: "dark", "light" or "system" (match the device). Dark by default.
    var appearanceMode: String = "dark"
    /// Per-feed layout choice (expanded / threaded), keyed by
    /// FeedMode.rawValue. A compact choice saved by an older build (here or
    /// in the legacy `feedCompactModes` key) is rewritten as expanded on load
    /// (`FeedLayoutMode.migrateCompact`).
    /// New installs open the timeline feeds in Threaded View (Logen,
    /// 2026-10-08). Saved configs keep their own, including older ones
    /// without this key (see `init(from:)`).
    var feedLayoutModes: [String: String] = Dictionary(uniqueKeysWithValues:
        ["Following", "Discovery", "Global", "Hashtags", "Popular", "Catch Up", "Underrated"].map { ($0, "threaded") })
    var defaultReactionEmoji: String = "❤️" // Default emoji for quick reactions
    var appIcon: String = "Default" // Selected app icon name
    var zapsOnlyMode: Bool = false // When true, likes/reactions are removed from the UI entirely; zaps become the primary engagement + notification signal
    var disableTabBarAnimation: Bool = false // When true, the bottom tab bar stays fully expanded and never shrinks/hides on scroll
    /// The floating "New Posts" pill over the feed. Off, waiting posts load
    /// on pull-to-refresh (or by themselves at the top with Auto-Load).
    var showNewPostsPill: Bool = true
    /// Settings › Appearance › Solid Buttons: bars, pills and floating
    /// buttons drop Liquid Glass for an opaque fill (`SolidChrome`). Off by default.
    var solidButtons: Bool = false
    /// Lines of text a thread's root shows in Threaded View; replies show one fewer.
    var threadedLineLimit: Int = HavenConfig.defaultThreadedLineLimit
    static let defaultThreadedLineLimit = 5
    static let lineLimitRange = 1...12
    /// ISO 639-1 codes the Global feed is narrowed to. Empty shows every language.
    var globalFeedLanguages: [String] = []
    /// A Translate button under posts written in another language.
    var showTranslateButton: Bool = true
    /// ISO 639-1 code posts are translated into. Empty follows the device language.
    var translateTargetLanguage: String = ""
    /// Global shows everyone, not only people in your Web of Trust. Off by default.
    var globalShowsEveryone: Bool = false
    /// Appearance → "Hide Nostr Vault logo on posts": hides `NostrVaultBadge`,
    /// the vault mark beside the author's name on posts sent from Nostr Vault.
    /// Off by default, so the logo shows.
    var hideNostrVaultBadge: Bool = false
    /// Settings › Feeds › Reach: a feed's raw value to a `WebGate.Reach`
    /// raw value, only where it differs from the default (`FeedReach`).
    var feedReach: [String: String] = [:]
    /// Feeds › "Show 'Outside your web' under posts" (Logen 2026-11-18). Off:
    /// a post shows no fold row for replies and quotes from outside your
    /// web. They stay in Vault › ··· › Outside your web.
    var showsOutsideUnderPosts: Bool = true
    /// Settings › Media Servers › Upload Quality (Logen 2026-11-26): "standard"
    /// shrinks photos and videos for notes, share, live chat and DMs;
    /// "original" sends them as they are. Location is removed either way. The
    /// Media tab always sends originals. See UploadQuality.
    var uploadQuality: String = UploadQuality.standard
    /// Settings › Feed › Low Data: "auto" (follows Low Data Mode), "on" or "off" (MediaPolicy.LowDataMode).
    var lowDataMode: String = MediaPolicy.LowDataMode.auto.rawValue
    /// Settings › Feeds › Discovery reach: the shown score (0-100) Underrated
    /// and Discovery admit from the desktop Vault's rank. nil: the rank
    /// file's own starting bar (`DiscoveryReach.bar`).
    var discoveryBar: Double? = nil

    // Mac relay (iOS only)
    var macRelayURL: String = "" // wss:// URL to a remote Mac Haven relay to sync missed notes
    /// The owner's desktop Vaults (DesktopVault, PLANS/NV_DESKTOP_VAULTS_PLAN.md
    /// §2.1). Replaces `macRelayURL`, which is left as it was for older builds.
    var desktopVaults: [DesktopVault] = []
    /// The `macRelayURL` value `desktopVaults` last took in
    /// (DesktopVaultsLogic.takingInSlot); nil until the one-time migration.
    var desktopVaultsSlot: String?
    /// Addresses of Vaults deleted on Desktop Vaults (DesktopVaultsEditing
    /// .removedKey), so the slot or a paired Mac doesn't bring them back.
    var desktopVaultsRemoved: [String] = []
    /// Your Devices › Public on the web (Mac): list this vault's own domain in
    /// the owner's published lists. nil until the owner touches the switch:
    /// then a domain already set keeps being listed (`listsOwnDomain`).
    var publicOnWeb: Bool?
    /// Your Devices › Keep a full copy on this phone (multi-Mac rules §3).
    /// nil = on, for new and existing phones (Logen's pick 1); only an owner
    /// who turns it off stores false (`YourDevicesLogic.keepsFullCopy`).
    /// Macs and boxes always keep a full copy and never read it.
    var keepFullCopy: Bool?
    /// Under the full-copy switch: catch-up moves files on Wi-Fi only. nil = on.
    var fullCopyWifiOnly: Bool?
    
    // NWC (Nostr Wallet Connect)
    var nwcURI: String = ""
    var defaultZapAmount: Int = WalletRules.newUserDefaultZapMsats // In millisats; 21 sats for new users, saved values kept

    // Bitcoin Taproot wallet (derived from Nostr keypair via BIP-341)
    var showBitcoinWallet: Bool = false

    // NIP-46 Remote Signing
    var signingMode: String = "local" // "local" or "nip46"
    var nip46BunkerURI: String = "" // Full bunker:// URI for reconnection
    var nip46SignerPubkey: String = "" // Remote signer's hex pubkey
    var nip46RelayURL: String = "" // Shared relay URL for NIP-46 communication
    var nip46Secret: String = "" // Auth secret from bunker URI
    var nip46ClientSecretKey: String = "" // Client keypair hex secret (for NIP-44 channel encryption)
    var nip46ClientPubkey: String = "" // Client keypair hex pubkey

    // Notifications (generated on-device; there is no push server)
    var enableRemotePushServer: Bool = false // Kept for migration only
    var enablePushNotifications: Bool = false
    /// "N new notes in your feed" after a spell away. Off by default: it is a
    /// summary of everyone you follow, not of anything addressed to you, and it
    /// used to fire from every background wake with no way to turn it off.
    var enableFeedNotifications: Bool = false
    /// Off: a note from one of your accounts that tags another of your
    /// accounts on this device makes no Vault line and no alert.
    var notifyOwnAccountTags: Bool = false
    /// DM notifications show the message text. Off by default (Logen,
    /// 2026-11-12): sender only. A config saved before the setting existed
    /// decodes to off; a saved choice is kept.
    var showDMTextInNotifications: Bool = false
    var notificationPrefsPerAccount: [String: NotificationPreferences] = [:]
    var notificationSoundName: String = NotificationSound.defaultSound.rawValue
    
    // Private Relay
    var privateRelayName: String = "Nostr Vault Private"
    var privateRelayDescription: String = "My private Nostr Vault relay"
    var privateRelayIcon: String = ""
    
    // Chat Relay
    var chatRelayName: String = "Nostr Vault Chat"
    var chatRelayDescription: String = "Private chat relay"
    var chatRelayIcon: String = ""
    var chatRelayWotDepth: Int = 3
    var chatRelayWotRefreshHours: Int = 24
    var wotRefreshInterval: String = "24h"
    var chatRelayMinFollowers: Int = 3
    /// Every other account's own Follow Distance (HavenConfig+AccountReach).
    var reachPerAccount: [String: AccountReach] = [:]
    
    // Outbox Relay (Public)
    var outboxRelayName: String = "Nostr Vault Public"
    var outboxRelayDescription: String = "Public outbox relay"
    var outboxRelayIcon: String = ""
    var outboxMaxEventsPerMinute: Int = 100
    var outboxMaxConnectionsPerMinute: Int = 5
    
    // Inbox Relay
    var inboxRelayName: String = "Nostr Vault Inbox"
    var inboxRelayDescription: String = "Personal inbox relay"
    var inboxRelayIcon: String = ""
    // Drives BOTH Go sync loops (inbox catch-up AND feed sync); each round
    // materializes the full windowed local set per store. 60s pinned the CPU
    // once the DBs grew past what a round could reconcile inside the tick —
    // live subscriptions cover real-time delivery, this only heals gaps.
    var inboxPullIntervalSeconds: Int = 900
    
    // Import
    var importStartDate: String = "2023-01-01"
    var importSeedRelaysFile: String = "relays_import.json"
    /// Extra relays the owner picked to import from, on top of their own
    /// read and write relays (`vaultSeedRelays`). Empty by default: the vault
    /// reads only the owner's own list (Logen 2026-11-08; VaultSeedRelays).
    var importSeedRelays: [String] = []
    var importOwnerNotesFetchTimeoutSeconds: Int = 60
    var importTaggedNotesFetchTimeoutSeconds: Int = 120

    // Blossom Mirrors
    var blossomMirrors: [String] = []
    var autoMirrorMedia: Bool = false
    /// Picking a nostr.build GIF downloads it and uploads it to your own
    /// Blossom servers, instead of posting nostr.build's link.
    var saveGifsToBlossom: Bool = false
    /// When `blossomMirrors` last changed, in Unix seconds: the created_at of
    /// a published kind 10063 this device adopted, or the time it was edited
    /// here. nil = never set, which any published list beats.
    var blossomMirrorsUpdatedAt: Int64? = nil

    /// Where a brand-new account's photos go when it has no server of its own.
    /// blossomMirrors is otherwise empty on a fresh install, and with no
    /// outside server a photo (the profile picture included) lives only on the
    /// phone and can't be shown to anyone else. Both accepted an upload signed
    /// by a never-seen key and returned the blob under its own sha256
    /// (checked 2026-10-07). nostr.build first at Logen's request (its blobs
    /// are served from blossom.band), Primal second. Only setup's New to
    /// Nostr path applies this.
    static let newAccountBlossomMirrors = ["https://blossom.nostr.build", "https://blossom.primal.net"]

    /// Former default mirrors that no longer exist (kylezien is NXDOMAIN,
    /// satellite's CDN is dead — verified 2026-07). Configs written by old
    /// builds may still carry them; they fail every upload and add timeout
    /// latency to every post, so they are dropped on config load.
    static let defunctMirrorHosts: Set<String> = ["blossom.kylezien.com", "cdn.satellite.earth"]

    static func isDefunctMirror(_ urlString: String) -> Bool {
        let lowered = urlString.lowercased()
        return defunctMirrorHosts.contains { lowered.contains($0) }
    }

    // FIPS Blossom Publishing
    var fipsPublishEnabled: Bool = false
    /// "detected" | "custom". "owner" (the account npub as a mesh address)
    /// is gone (Tron S3, Desktop Vaults P8): a saved one reads as "detected".
    var fipsAddressSource: String = "detected"
    var fipsCustomNpub: String = ""

    // FIPS Mesh: the owner's own devices (one list both ways) and where a
    // posted photo goes (MeshPhotoDestination raw value; stored only, the
    // upload path reads it).
    var meshDevices: [MeshDevice] = []
    var meshPhotoDestination: String = MeshPhotoDestination.publicServer.rawValue

    // Blastr
    var blastrRelaysFile: String = "relays_blastr.json"
    // Default broadcast relays: the same five as the read relays (Logen,
    // 2026-10-31), so a new account publishes, and advertises in its relay
    // list, the servers it reads from.
    var blastrRelays: [String] = HavenConfig.starterRelays

    /// A new account's starter relays, My posts and Mentions (read and
    /// write), and the Recommended set in Settings > Relays. Logen
    /// 2026-11-29: primal + btcforplebs, both proven to take posts from
    /// strangers (an inbox must); damus out (it bans us), never nos.lol;
    /// snort out of the published list. Saved lists keep what they hold.
    static let starterRelays = [
        "wss://relay.primal.net",
        "wss://relay.btcforplebs.com"
    ]
    
    // Feed Reading
    // nos.lol and nostr.mom dropped (2026-10-12: both time out on connect).
    // Damus and Snort keep the first three read relays all live.
    var feedRelays: [String] = HavenConfig.starterRelays

    // NIP-17: DM Relays (kind 10050)
    var dmRelays: [String] = HavenConfig.starterRelays
    /// When `dmRelays` last changed, in Unix seconds: the user's own edit, or
    /// the created_at of a published kind 10050 this device adopted. Devices
    /// compare it with the newest published list at launch so the most recent
    /// change wins, instead of each device overwriting the list with whatever
    /// it happens to hold. nil = never set (the defaults), which any published
    /// list beats.
    var dmRelaysUpdatedAt: Int64? = nil

    /// When the read and write lists (`feedRelays`, `blastrRelays`) last
    /// changed, in Unix seconds: a Save in Settings > Relays, or the
    /// created_at of the owner's published kind 10002 this device adopted.
    /// nil = still the app's starter relays, which any published list
    /// replaces (Logen 2026-11-01). See `adoptRelayList`.
    var relayListUpdatedAt: Int64? = nil

    /// Every other account's own relay lists, by lowercase hex (#3939). The
    /// owner's are the fields above, unchanged; an account with no entry yet
    /// uses its published lists once they are looked up. See
    /// `HavenConfig+ActiveRelays`.
    var relayListsPerAccount: [String: AccountRelayLists] = [:]

    /// Relays the app never connects to (Never connect), published as the
    /// owner's blocked relay list (NIP-51 kind 10006). Enforced in
    /// `WebSocketClient` through `RelayBlocklist`.
    var blockedRelays: [String] = []

    /// Set once `deadRelayHosts` have been dropped from the saved relay lists
    /// (`dropDeadRelaysOnce`). A fresh config never had them.
    var droppedDeadRelays: Bool = true

    // Whitelisted Npubs (multi-npub support)
    var whitelistedNpubs: [String] = []
    var whitelistedNpubsFile: String = "whitelisted_npubs.json"
    
    // Active account for UI browsing (empty = use ownerNpub)
    var activeAccountNpub: String = ""
    
    // Per-account encrypted private keys: [npub: ncryptsec]
    // The owner key is stored separately (ownerNcryptsec). This dict is only for whitelisted accounts.
    var accountCredentials: [String: String] = [:]

    // Per-account NIP-46 bunker configs: [npub: AccountBunkerConfig]
    var accountBunkerConfigs: [String: AccountBunkerConfig] = [:]

    // Per-account signing mode preference: [npub: "local" | "nip46"]
    // When set, overrides auto-detection. Allows accounts to hold both a local key and a bunker.
    var accountSigningModes: [String: String] = [:]

    // Per-account NIP-65 relay list publishing: [npub: enabled]
    // When true, publishes Kind 10002 advertising this relay as the account's inbox.
    var publishRelayListPerAccount: [String: Bool] = [:]

    // Blacklisted Npubs
    var blacklistedNpubs: [String] = []
    var blacklistedNpubsFile: String = "blacklisted_npubs.json"

    // Per-account blocked list (dictionary of npub: [blocked npubs])
    var blockedNpubsPerAccount: [String: [String]] = [:]

    /// All npubs blocked on ANY configured account, combined. The relay-level
    /// blacklist (BLACKLISTED_NPUBS_FILE / the live UpdateBlacklistC push) is
    /// global, not per-account — blocking someone on any account should stop
    /// the relay importing/notifying about them for every account on this
    /// device, not just the one that blocked them. blacklistedNpubs itself is
    /// left untouched by this: it's the legacy owner-only field several UI
    /// call sites still read as a fallback, not something to repurpose.
    var allBlockedNpubsAcrossAccounts: [String] {
        var combined = Set(blockedNpubsPerAccount.values.flatMap { $0 })
        combined.formUnion(blacklistedNpubs)
        return Array(combined)
    }
    /// Block changes the published list doesn't show yet (npub: changes).
    var unpublishedBlocksPerAccount: [String: UnpublishedBlocks] = [:]
    // Last processed/published Kind 10000 event timestamp per account (npub: created_at)
    var blockedNpubsLastSyncTimestamp: [String: Int64] = [:]

    // Backup
    var backupProvider: String = "none" // none, s3
    var backupIntervalHours: Int = 24

    // S3
    var s3AccessKeyId: String = ""
    var s3SecretKey: String = ""
    var s3Endpoint: String = ""
    var s3Region: String = ""
    var s3BucketName: String = ""
    
    static let `default` = HavenConfig()
    
    // MARK: - Decodable implementation to handle migrations
    
    /// Keys older builds wrote for the retired Compact View; read once on
    /// load so a compact feed migrates, never written back.
    private enum LegacyCompactKeys: String, CodingKey {
        case feedCompactModes
    }

    enum CodingKeys: String, CodingKey {
        case ownerNpub, relayURL, relayPort, dbEngine, blossomPath, logLevel
        case launchAtLogin, autoStartRelay, hasCompletedSetup, hasSeenWelcome, hasAcceptedToS, setupMode, hasCompletedInitialImport, autoplayVideos, vertexLookups, fanfaresAutoCheck, ownerNcryptsec, ownerNsec, showReplies, repliesBackOnV1, nwcURI, defaultZapAmount, themeColor, autoLoadNewPosts, showReposts, showBitcoinWallet, followingPublicRelays, followingPublicRelaysOnV1
        case useOLED, textSizeScale, appearanceMode, feedLayoutModes, defaultReactionEmoji, appIcon, zapsOnlyMode, disableTabBarAnimation, showNewPostsPill, solidButtons, threadedLineLimit, globalFeedLanguages, globalShowsEveryone, showTranslateButton, translateTargetLanguage, hideNostrVaultBadge, feedReach, showsOutsideUnderPosts, discoveryBar, uploadQuality, lowDataMode
        case signingMode, nip46BunkerURI, nip46SignerPubkey, nip46RelayURL, nip46Secret, nip46ClientSecretKey, nip46ClientPubkey
        case enableRemotePushServer, enablePushNotifications, notificationPrefsPerAccount, notificationSoundName, enableFeedNotifications, notifyOwnAccountTags, showDMTextInNotifications
        case macRelayURL, publicOnWeb, keepFullCopy, fullCopyWifiOnly
        case desktopVaults, desktopVaultsSlot, desktopVaultsRemoved
        case privateRelayName, privateRelayDescription, privateRelayIcon
        case chatRelayName, chatRelayDescription, chatRelayIcon, chatRelayWotDepth, chatRelayWotRefreshHours, wotRefreshInterval, chatRelayMinFollowers
        case outboxRelayName, outboxRelayDescription, outboxRelayIcon, outboxMaxEventsPerMinute, outboxMaxConnectionsPerMinute
        case inboxRelayName, inboxRelayDescription, inboxRelayIcon, inboxPullIntervalSeconds
        case importStartDate, importSeedRelaysFile, importSeedRelays, importOwnerNotesFetchTimeoutSeconds, importTaggedNotesFetchTimeoutSeconds
        case blossomMirrors, blossomMirrorsUpdatedAt, autoMirrorMedia, saveGifsToBlossom
        case fipsPublishEnabled, fipsAddressSource, fipsCustomNpub
        case meshDevices, meshPhotoDestination
        case blastrRelaysFile, blastrRelays
        case feedRelays, dmRelays, dmRelaysUpdatedAt, relayListUpdatedAt, blockedRelays, droppedDeadRelays
        case relayListsPerAccount
        case whitelistedNpubs, whitelistedNpubsFile
        case blacklistedNpubs, blacklistedNpubsFile
        case blockedNpubsPerAccount, unpublishedBlocksPerAccount
        case reachPerAccount
        case blockedNpubsLastSyncTimestamp
        case activeAccountNpub
        case accountCredentials
        case accountBunkerConfigs
        case accountSigningModes
        case publishRelayListPerAccount
        case backupProvider, backupIntervalHours
        case s3AccessKeyId, s3SecretKey, s3Endpoint, s3Region, s3BucketName
    }
    
    init() {}
    
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = HavenConfig.default
        
        ownerNpub = try container.decodeIfPresent(String.self, forKey: .ownerNpub) ?? defaults.ownerNpub
        relayURL = try container.decodeIfPresent(String.self, forKey: .relayURL) ?? defaults.relayURL
        relayPort = try container.decodeIfPresent(Int.self, forKey: .relayPort) ?? defaults.relayPort
        dbEngine = try container.decodeIfPresent(String.self, forKey: .dbEngine) ?? defaults.dbEngine
        blossomPath = try container.decodeIfPresent(String.self, forKey: .blossomPath) ?? defaults.blossomPath
        logLevel = try container.decodeIfPresent(String.self, forKey: .logLevel) ?? defaults.logLevel
        launchAtLogin = try container.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? defaults.launchAtLogin
        autoStartRelay = try container.decodeIfPresent(Bool.self, forKey: .autoStartRelay) ?? defaults.autoStartRelay
        hasCompletedSetup = try container.decodeIfPresent(Bool.self, forKey: .hasCompletedSetup) ?? defaults.hasCompletedSetup
        hasSeenWelcome = try container.decodeIfPresent(Bool.self, forKey: .hasSeenWelcome) ?? defaults.hasSeenWelcome
        hasAcceptedToS = try container.decodeIfPresent(Bool.self, forKey: .hasAcceptedToS) ?? defaults.hasAcceptedToS
        setupMode = try container.decodeIfPresent(String.self, forKey: .setupMode) ?? defaults.setupMode
        hasCompletedInitialImport = try container.decodeIfPresent(Bool.self, forKey: .hasCompletedInitialImport) ?? defaults.hasCompletedInitialImport
        autoplayVideos = try container.decodeIfPresent(Bool.self, forKey: .autoplayVideos) ?? defaults.autoplayVideos
        vertexLookups = try container.decodeIfPresent(Bool.self, forKey: .vertexLookups) ?? defaults.vertexLookups
        fanfaresAutoCheck = try container.decodeIfPresent(Bool.self, forKey: .fanfaresAutoCheck) ?? defaults.fanfaresAutoCheck
        ownerNcryptsec = try container.decodeIfPresent(String.self, forKey: .ownerNcryptsec) ?? defaults.ownerNcryptsec
        ownerNsec = try container.decodeIfPresent(String.self, forKey: .ownerNsec) ?? defaults.ownerNsec
        showReplies = try container.decodeIfPresent(Bool.self, forKey: .showReplies) ?? defaults.showReplies
        // Once: the switch turns on for everyone, whatever the old card's
        // answer was (2026-12-11). Turned off after that, it stays off.
        if try container.decodeIfPresent(Bool.self, forKey: .followingPublicRelaysOnV1) == true {
            followingPublicRelays = try container.decodeIfPresent(Bool.self, forKey: .followingPublicRelays) ?? true
        } else {
            followingPublicRelays = true
        }
        followingPublicRelaysOnV1 = true
        nwcURI = try container.decodeIfPresent(String.self, forKey: .nwcURI) ?? defaults.nwcURI
        macRelayURL = try container.decodeIfPresent(String.self, forKey: .macRelayURL) ?? defaults.macRelayURL
        // One Vault a newer app wrote that this one can't read is skipped on its own.
        desktopVaultsSlot = try container.decodeIfPresent(String.self, forKey: .desktopVaultsSlot)
        desktopVaultsRemoved = (try? container.decodeIfPresent([String].self, forKey: .desktopVaultsRemoved)) ?? []
        do {
            desktopVaults = try container.decodeIfPresent([LossyDesktopVault].self, forKey: .desktopVaults)?
                .compactMap(\.vault) ?? defaults.desktopVaults
        } catch {
            // The whole list is unreadable: take the slot in again (§3), or
            // the slot's Vault would drop out of every list for good.
            desktopVaults = defaults.desktopVaults
            desktopVaultsSlot = nil
        }
        publicOnWeb = try container.decodeIfPresent(Bool.self, forKey: .publicOnWeb)
        keepFullCopy = try container.decodeIfPresent(Bool.self, forKey: .keepFullCopy)
        fullCopyWifiOnly = try container.decodeIfPresent(Bool.self, forKey: .fullCopyWifiOnly)
        defaultZapAmount = try container.decodeIfPresent(Int.self, forKey: .defaultZapAmount) ?? defaults.defaultZapAmount
        // Retired themes (purple/blue/green/pink/slate) resolve to orange rather
        // than being carried forward as an unrenderable key.
        let savedTheme = try container.decodeIfPresent(String.self, forKey: .themeColor) ?? defaults.themeColor
        // A picked accent is saved as "#rrggbb" (Settings › Appearance › Accent).
        let isHex = savedTheme.range(of: "^#[0-9a-fA-F]{6}$", options: .regularExpression) != nil
        themeColor = isHex ? savedTheme.lowercased() : AppTheme(rawValue: savedTheme)?.rawValue ?? AppTheme.orange.rawValue
        autoLoadNewPosts = try container.decodeIfPresent(Bool.self, forKey: .autoLoadNewPosts) ?? defaults.autoLoadNewPosts
        showReposts = try container.decodeIfPresent(Bool.self, forKey: .showReposts) ?? defaults.showReposts
        showBitcoinWallet = try container.decodeIfPresent(Bool.self, forKey: .showBitcoinWallet) ?? defaults.showBitcoinWallet
        // Ignore any saved value: OLED is the only appearance, so an install
        // that had it switched off must not come back looking like the old theme.
        useOLED = true
        textSizeScale = try container.decodeIfPresent(Double.self, forKey: .textSizeScale) ?? defaults.textSizeScale
        appearanceMode = try container.decodeIfPresent(String.self, forKey: .appearanceMode) ?? defaults.appearanceMode
        // Read only to migrate: older builds saved a per-feed compact switch.
        let legacy = try decoder.container(keyedBy: LegacyCompactKeys.self)
        let feedCompactModes = try legacy.decodeIfPresent([String: Bool].self, forKey: .feedCompactModes) ?? [:]
        // Not `defaults`: a config from before this key existed keeps its
        // legacy compact choice instead of jumping to Threaded View.
        feedLayoutModes = try container.decodeIfPresent([String: String].self, forKey: .feedLayoutModes) ?? [:]
        // Compact view is gone (Logen, 2026-11-11): a compact feed opens
        // expanded. Replies go off only for the legacy per-feed compact
        // switch, which no copied settings file can bring back; a
        // "condensed" layout (one can, 11/14) changes the layout only.
        let saved = feedLayoutModes
        let migrated = FeedLayoutMode.migrateCompact(layouts: saved, legacyCompact: feedCompactModes)
        feedLayoutModes = migrated.layouts
        let legacyCompact = feedCompactModes.contains { $0.value && saved[$0.key] == nil }
        if legacyCompact { showReplies = false }
        // Once: a copied "condensed" layout turned replies off on every load
        // until 11/14, so they come back on.
        if try container.decodeIfPresent(Bool.self, forKey: .repliesBackOnV1) != true, !legacyCompact {
            showReplies = true
        }
        repliesBackOnV1 = true
        defaultReactionEmoji = try container.decodeIfPresent(String.self, forKey: .defaultReactionEmoji) ?? defaults.defaultReactionEmoji
        appIcon = try container.decodeIfPresent(String.self, forKey: .appIcon) ?? defaults.appIcon
        zapsOnlyMode = try container.decodeIfPresent(Bool.self, forKey: .zapsOnlyMode) ?? defaults.zapsOnlyMode
        disableTabBarAnimation = try container.decodeIfPresent(Bool.self, forKey: .disableTabBarAnimation) ?? defaults.disableTabBarAnimation
        showNewPostsPill = try container.decodeIfPresent(Bool.self, forKey: .showNewPostsPill) ?? defaults.showNewPostsPill
        solidButtons = try container.decodeIfPresent(Bool.self, forKey: .solidButtons) ?? defaults.solidButtons
        threadedLineLimit = try container.decodeIfPresent(Int.self, forKey: .threadedLineLimit) ?? defaults.threadedLineLimit
        globalFeedLanguages = try container.decodeIfPresent([String].self, forKey: .globalFeedLanguages) ?? defaults.globalFeedLanguages
        showTranslateButton = try container.decodeIfPresent(Bool.self, forKey: .showTranslateButton) ?? defaults.showTranslateButton
        translateTargetLanguage = try container.decodeIfPresent(String.self, forKey: .translateTargetLanguage) ?? defaults.translateTargetLanguage
        globalShowsEveryone = try container.decodeIfPresent(Bool.self, forKey: .globalShowsEveryone) ?? defaults.globalShowsEveryone
        hideNostrVaultBadge = try container.decodeIfPresent(Bool.self, forKey: .hideNostrVaultBadge) ?? defaults.hideNostrVaultBadge
        feedReach = try container.decodeIfPresent([String: String].self, forKey: .feedReach) ?? defaults.feedReach
        showsOutsideUnderPosts = try container.decodeIfPresent(Bool.self, forKey: .showsOutsideUnderPosts) ?? defaults.showsOutsideUnderPosts
        uploadQuality = try container.decodeIfPresent(String.self, forKey: .uploadQuality) ?? defaults.uploadQuality
        lowDataMode = try container.decodeIfPresent(String.self, forKey: .lowDataMode) ?? defaults.lowDataMode
        discoveryBar = try container.decodeIfPresent(Double.self, forKey: .discoveryBar)

        signingMode = try container.decodeIfPresent(String.self, forKey: .signingMode) ?? defaults.signingMode
        nip46BunkerURI = try container.decodeIfPresent(String.self, forKey: .nip46BunkerURI) ?? defaults.nip46BunkerURI
        nip46SignerPubkey = try container.decodeIfPresent(String.self, forKey: .nip46SignerPubkey) ?? defaults.nip46SignerPubkey
        nip46RelayURL = try container.decodeIfPresent(String.self, forKey: .nip46RelayURL) ?? defaults.nip46RelayURL
        nip46Secret = try container.decodeIfPresent(String.self, forKey: .nip46Secret) ?? defaults.nip46Secret
        nip46ClientSecretKey = try container.decodeIfPresent(String.self, forKey: .nip46ClientSecretKey) ?? defaults.nip46ClientSecretKey
        nip46ClientPubkey = try container.decodeIfPresent(String.self, forKey: .nip46ClientPubkey) ?? defaults.nip46ClientPubkey

        enableRemotePushServer = try container.decodeIfPresent(Bool.self, forKey: .enableRemotePushServer) ?? defaults.enableRemotePushServer

        enableFeedNotifications = try container.decodeIfPresent(Bool.self, forKey: .enableFeedNotifications) ?? defaults.enableFeedNotifications
        notifyOwnAccountTags = try container.decodeIfPresent(Bool.self, forKey: .notifyOwnAccountTags) ?? defaults.notifyOwnAccountTags
        showDMTextInNotifications = try container.decodeIfPresent(Bool.self, forKey: .showDMTextInNotifications) ?? defaults.showDMTextInNotifications

        // Migrate: if enablePushNotifications was never saved, carry forward enableRemotePushServer
        if let newValue = try container.decodeIfPresent(Bool.self, forKey: .enablePushNotifications) {
            enablePushNotifications = newValue
        } else {
            enablePushNotifications = enableRemotePushServer
        }
        notificationPrefsPerAccount = try container.decodeIfPresent([String: NotificationPreferences].self, forKey: .notificationPrefsPerAccount) ?? defaults.notificationPrefsPerAccount
        // Falls back to the default whenever the saved value doesn't match a known
        // sound — covers both a fresh install and an existing config still carrying
        // the retired "notification" name from before sounds became selectable.
        let savedSound = try container.decodeIfPresent(String.self, forKey: .notificationSoundName) ?? defaults.notificationSoundName
        notificationSoundName = NotificationSound(rawValue: savedSound)?.rawValue ?? NotificationSound.defaultSound.rawValue
        
        privateRelayName = try container.decodeIfPresent(String.self, forKey: .privateRelayName) ?? defaults.privateRelayName
        privateRelayDescription = try container.decodeIfPresent(String.self, forKey: .privateRelayDescription) ?? defaults.privateRelayDescription
        privateRelayIcon = try container.decodeIfPresent(String.self, forKey: .privateRelayIcon) ?? defaults.privateRelayIcon
        
        chatRelayName = try container.decodeIfPresent(String.self, forKey: .chatRelayName) ?? defaults.chatRelayName
        chatRelayDescription = try container.decodeIfPresent(String.self, forKey: .chatRelayDescription) ?? defaults.chatRelayDescription
        chatRelayIcon = try container.decodeIfPresent(String.self, forKey: .chatRelayIcon) ?? defaults.chatRelayIcon
        chatRelayWotDepth = try container.decodeIfPresent(Int.self, forKey: .chatRelayWotDepth) ?? defaults.chatRelayWotDepth
        chatRelayWotRefreshHours = try container.decodeIfPresent(Int.self, forKey: .chatRelayWotRefreshHours) ?? defaults.chatRelayWotRefreshHours
        wotRefreshInterval = try container.decodeIfPresent(String.self, forKey: .wotRefreshInterval) ?? defaults.wotRefreshInterval
        chatRelayMinFollowers = try container.decodeIfPresent(Int.self, forKey: .chatRelayMinFollowers) ?? defaults.chatRelayMinFollowers
        reachPerAccount = (try? container.decodeIfPresent([String: AccountReach].self, forKey: .reachPerAccount)) ?? defaults.reachPerAccount
        
        outboxRelayName = try container.decodeIfPresent(String.self, forKey: .outboxRelayName) ?? defaults.outboxRelayName
        outboxRelayDescription = try container.decodeIfPresent(String.self, forKey: .outboxRelayDescription) ?? defaults.outboxRelayDescription
        outboxRelayIcon = try container.decodeIfPresent(String.self, forKey: .outboxRelayIcon) ?? defaults.outboxRelayIcon
        outboxMaxEventsPerMinute = try container.decodeIfPresent(Int.self, forKey: .outboxMaxEventsPerMinute) ?? defaults.outboxMaxEventsPerMinute
        outboxMaxConnectionsPerMinute = try container.decodeIfPresent(Int.self, forKey: .outboxMaxConnectionsPerMinute) ?? defaults.outboxMaxConnectionsPerMinute
        
        inboxRelayName = try container.decodeIfPresent(String.self, forKey: .inboxRelayName) ?? defaults.inboxRelayName
        inboxRelayDescription = try container.decodeIfPresent(String.self, forKey: .inboxRelayDescription) ?? defaults.inboxRelayDescription
        inboxRelayIcon = try container.decodeIfPresent(String.self, forKey: .inboxRelayIcon) ?? defaults.inboxRelayIcon
        // Clamp persisted configs that still carry the old 60s default — no
        // UI exposes this value, so anything below 5 min is a legacy save.
        inboxPullIntervalSeconds = max(
            try container.decodeIfPresent(Int.self, forKey: .inboxPullIntervalSeconds) ?? defaults.inboxPullIntervalSeconds,
            300
        )
        
        importStartDate = try container.decodeIfPresent(String.self, forKey: .importStartDate) ?? defaults.importStartDate
        importSeedRelaysFile = try container.decodeIfPresent(String.self, forKey: .importSeedRelaysFile) ?? defaults.importSeedRelaysFile
        importSeedRelays = try container.decodeIfPresent([String].self, forKey: .importSeedRelays) ?? defaults.importSeedRelays
        importOwnerNotesFetchTimeoutSeconds = try container.decodeIfPresent(Int.self, forKey: .importOwnerNotesFetchTimeoutSeconds) ?? defaults.importOwnerNotesFetchTimeoutSeconds
        importTaggedNotesFetchTimeoutSeconds = try container.decodeIfPresent(Int.self, forKey: .importTaggedNotesFetchTimeoutSeconds) ?? defaults.importTaggedNotesFetchTimeoutSeconds

        blossomMirrors = (try container.decodeIfPresent([String].self, forKey: .blossomMirrors) ?? defaults.blossomMirrors)
            .filter { !HavenConfig.isDefunctMirror($0) }
        blossomMirrorsUpdatedAt = try container.decodeIfPresent(Int64.self, forKey: .blossomMirrorsUpdatedAt)
        autoMirrorMedia = try container.decodeIfPresent(Bool.self, forKey: .autoMirrorMedia) ?? defaults.autoMirrorMedia
        saveGifsToBlossom = try container.decodeIfPresent(Bool.self, forKey: .saveGifsToBlossom) ?? defaults.saveGifsToBlossom

        fipsPublishEnabled = try container.decodeIfPresent(Bool.self, forKey: .fipsPublishEnabled) ?? defaults.fipsPublishEnabled
        fipsAddressSource = Self.fipsAddressSource(try container.decodeIfPresent(String.self, forKey: .fipsAddressSource))
        fipsCustomNpub = try container.decodeIfPresent(String.self, forKey: .fipsCustomNpub) ?? defaults.fipsCustomNpub
        // An entry a newer app wrote (a role this one doesn't know) is skipped
        // on its own, so it neither stops the config loading nor drops the rest.
        meshDevices = (try? container.decodeIfPresent([LossyMeshDevice].self, forKey: .meshDevices))?
            .compactMap(\.device) ?? defaults.meshDevices
        meshPhotoDestination = try container.decodeIfPresent(String.self, forKey: .meshPhotoDestination) ?? defaults.meshPhotoDestination

        blastrRelaysFile = try container.decodeIfPresent(String.self, forKey: .blastrRelaysFile) ?? defaults.blastrRelaysFile
        blastrRelays = try container.decodeIfPresent([String].self, forKey: .blastrRelays) ?? defaults.blastrRelays
        
        feedRelays = try container.decodeIfPresent([String].self, forKey: .feedRelays) ?? defaults.feedRelays
        dmRelays = try container.decodeIfPresent([String].self, forKey: .dmRelays) ?? defaults.dmRelays
        dmRelaysUpdatedAt = try container.decodeIfPresent(Int64.self, forKey: .dmRelaysUpdatedAt)
        // A config from before the stamp: lists still made only of relays
        // the app has shipped count as never edited, so the owner's own
        // published list replaces them. Any other relay means they were
        // edited here, and they are kept until a newer list is published.
        relayListUpdatedAt = try container.decodeIfPresent(Int64.self, forKey: .relayListUpdatedAt)
            ?? (Self.relayListsLookUnedited(read: feedRelays, write: blastrRelays)
                ? nil : Int64(Date().timeIntervalSince1970))
        blockedRelays = try container.decodeIfPresent([String].self, forKey: .blockedRelays) ?? []
        droppedDeadRelays = try container.decodeIfPresent(Bool.self, forKey: .droppedDeadRelays) ?? false

        
        whitelistedNpubs = try container.decodeIfPresent([String].self, forKey: .whitelistedNpubs) ?? defaults.whitelistedNpubs
        whitelistedNpubsFile = try container.decodeIfPresent(String.self, forKey: .whitelistedNpubsFile) ?? defaults.whitelistedNpubsFile
        
        blacklistedNpubs = try container.decodeIfPresent([String].self, forKey: .blacklistedNpubs) ?? defaults.blacklistedNpubs
        blacklistedNpubsFile = try container.decodeIfPresent(String.self, forKey: .blacklistedNpubsFile) ?? defaults.blacklistedNpubsFile
        
        blockedNpubsPerAccount = try container.decodeIfPresent([String: [String]].self, forKey: .blockedNpubsPerAccount) ?? defaults.blockedNpubsPerAccount
        unpublishedBlocksPerAccount = (try? container.decodeIfPresent([String: UnpublishedBlocks].self, forKey: .unpublishedBlocksPerAccount)) ?? [:]
        blockedNpubsLastSyncTimestamp = try container.decodeIfPresent([String: Int64].self, forKey: .blockedNpubsLastSyncTimestamp) ?? defaults.blockedNpubsLastSyncTimestamp

        activeAccountNpub = try container.decodeIfPresent(String.self, forKey: .activeAccountNpub) ?? defaults.activeAccountNpub
        accountCredentials = try container.decodeIfPresent([String: String].self, forKey: .accountCredentials) ?? defaults.accountCredentials
        accountBunkerConfigs = try container.decodeIfPresent([String: AccountBunkerConfig].self, forKey: .accountBunkerConfigs) ?? defaults.accountBunkerConfigs
        accountSigningModes = try container.decodeIfPresent([String: String].self, forKey: .accountSigningModes) ?? defaults.accountSigningModes
        publishRelayListPerAccount = try container.decodeIfPresent([String: Bool].self, forKey: .publishRelayListPerAccount) ?? defaults.publishRelayListPerAccount
        relayListsPerAccount = (try? container.decodeIfPresent([String: AccountRelayLists].self, forKey: .relayListsPerAccount))
            ?? defaults.relayListsPerAccount

        // Migration: move global NIP-46 config into per-account dict
        // (not a signer that hasn't answered setup yet: whose it is isn't known)
        if accountBunkerConfigs.isEmpty, hasCompletedSetup || setupMode != SetupResume.signerPending {
            adoptGlobalBunkerConfigForOwner()
        }

        backupProvider = try container.decodeIfPresent(String.self, forKey: .backupProvider) ?? defaults.backupProvider
        backupIntervalHours = try container.decodeIfPresent(Int.self, forKey: .backupIntervalHours) ?? defaults.backupIntervalHours

        s3AccessKeyId = try container.decodeIfPresent(String.self, forKey: .s3AccessKeyId) ?? defaults.s3AccessKeyId
        s3SecretKey = try container.decodeIfPresent(String.self, forKey: .s3SecretKey) ?? defaults.s3SecretKey
        s3Endpoint = try container.decodeIfPresent(String.self, forKey: .s3Endpoint) ?? defaults.s3Endpoint
        s3Region = try container.decodeIfPresent(String.self, forKey: .s3Region) ?? defaults.s3Region
        s3BucketName = try container.decodeIfPresent(String.self, forKey: .s3BucketName) ?? defaults.s3BucketName
    }
}

extension HavenConfig {
    /// Sats a one-tap zap sends for a `defaultZapAmount` in msats: never
    /// under 1 sat, so a setting below 1000 msats can't send a 0-sat zap.
    static func quickZapSats(msats: Int) -> Int { max(1, msats / 1000) }

    /// The one-tap zap amount in sats (see `quickZapSats(msats:)`).
    var quickZapSats: Int { Self.quickZapSats(msats: defaultZapAmount) }
}
