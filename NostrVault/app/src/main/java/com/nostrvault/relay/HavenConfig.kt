package com.nostrvault.relay

/**
 * Relay configuration data class -- Kotlin equivalent of the Swift HavenConfig struct.
 * Contains all fields needed by RelayConfiguration, services, and UI.
 */
@kotlinx.serialization.Serializable
data class HavenConfig(
    val ownerNpub: String = "",
    val relayURL: String = "ws://127.0.0.1:3355",
    val relayPort: Int = 3355,
    val dbEngine: String = "badger",
    val blossomPath: String = "blossom",
    val logLevel: String = "info",
    // Setup
    val hasCompletedSetup: Boolean = false,
    val setupMode: String = "full", // "full", "browse", or "newuser"
    val defaultFeedMode: String = "FOLLOWING", // "FOLLOWING", "POPULAR", etc.
    val hasCompletedInitialImport: Boolean = false, // Browse mode: tracks if first background import has run

    // Account management
    val activeAccountNpub: String? = null,
    // The owner's raw secret key. Held in memory only: ConfigStore keeps it in
    // CredentialStore (under the owner's pubkey), not in nostrvault_config.json.
    @kotlinx.serialization.Transient
    val ownerHexKey: String? = null,
    val ownerNcryptsec: String? = null,
    val signingMode: String = "local", // "local", "nip46", "amber"
    val amberSignerPackage: String = "com.greenart7c3.nostrsigner",

    // Multi-account (mirrors iOS HavenConfig per-account dictionaries).
    // accountNpubs is the roster of non-owner accounts; the owner is synthesized
    // by allAccountNpubs(). All maps are keyed by account npub. Default-empty for
    // backward compatibility with single-owner configs.
    val accountNpubs: List<String> = emptyList(),
    val accountBunkerConfigs: Map<String, AccountBunkerConfig> = emptyMap(),
    val accountSigningModes: Map<String, String> = emptyMap(),
    val publishRelayListPerAccount: Map<String, Boolean> = emptyMap(),
    /** Each added account's own relay lists, keyed by npub; the owner's are the top-level fields ([AccountRelayLists], #3939). */
    val relayListsPerAccount: Map<String, AccountRelayLists> = emptyMap(),

    // Whitelisted / Blacklisted
    val whitelistedNpubsFile: String = "",
    val blacklistedNpubsFile: String = "",
    val whitelistedNpubs: List<String>? = null,
    val blockedNpubs: List<String>? = null,
    // Per-account block list (mirrors iOS blockedNpubsPerAccount, keyed by
    // account npub), published as a NIP-51 kind-10000 mute list.
    // Default-empty for backward compatibility with old configs.
    val blockedNpubsPerAccount: Map<String, List<String>> = emptyMap(),
    // Per-account public blocks made here that no relay has taken yet. They stay when an older mute list is read
    // back, and go out with the next block; cleared once a relay has them (UnpublishedBlocks).
    val unpublishedBlocksPerAccount: Map<String, List<String>> = emptyMap(),
    // Per-account people muted in the private (encrypted) part of the
    // account's kind 10000, set in another client. They hide notes like any
    // block but are never written into the public "p" tags.
    val privateBlockedNpubsPerAccount: Map<String, List<String>> = emptyMap(),
    // Per-account muted words, hashtags and threads from the kind 10000:
    // public tags, and the private part when this device could open it.
    val mutedPerAccount: Map<String, com.nostrvault.data.model.MutedThings> = emptyMap(),
    val privateMutedPerAccount: Map<String, com.nostrvault.data.model.MutedThings> = emptyMap(),
    // Clean mode: mask swear words on screen (util/CleanMode). This device only, never published.
    val cleanMode: Boolean = false,

    // Private Relay
    val privateRelayName: String = "Nostr Vault Private",
    val privateRelayDescription: String = "Private relay",
    val privateRelayIcon: String = "",

    // Chat Relay
    val chatRelayName: String = "Nostr Vault Chat",
    val chatRelayDescription: String = "Chat relay",
    val chatRelayIcon: String = "",
    // 3 = follows plus who they follow, matching iOS. At 2 the trust graph is
    // exactly your follows, so Global (Web of Trust) equals Following and
    // Discovery (trusted but not followed) is always empty.
    val chatRelayWotDepth: Int = 3,
    val chatRelayWotRefreshHours: Int = 24,
    val chatRelayMinFollowers: Int = 3,
    /** Every other account's own Follow Distance, keyed by npub ([AccountReach], AccountReach.kt). */
    val reachPerAccount: Map<String, AccountReach> = emptyMap(),
    val wotRefreshInterval: String = "24h",

    // Outbox Relay
    val outboxRelayName: String = "Nostr Vault Outbox",
    val outboxRelayDescription: String = "Outbox relay",
    val outboxRelayIcon: String = "",
    val outboxMaxEventsPerMinute: Int = 100,
    val outboxMaxConnectionsPerMinute: Int = 30,

    // Inbox Relay
    val inboxRelayName: String = "Nostr Vault Inbox",
    val inboxRelayDescription: String = "Inbox relay",
    val inboxRelayIcon: String = "",
    val inboxPullIntervalSeconds: Int = 900, // match iOS; sub-5-min rounds treadmill the sync loop (Go clamps ≥300)

    // Import
    val importStartDate: String = "2023-01-01",
    val importSeedRelaysFile: String = "relays_import.json",
    /** Extra relays the owner picked to import from, on top of their own read and write relays ([vaultSeedRelays]). Empty by default: the vault reads only the owner's own list (Logen 2026-11-08; [VaultSeedRelays]). */
    val importSeedRelays: List<String> = emptyList(),

    // Backup
    val backupProvider: String = "",
    val backupIntervalHours: Int = 24,
    // No S3 fields: nothing on Android set them, and plaintext keys don't belong in this file. An old file's
    // s3* keys are ignored on read and gone from the next save (iOS keeps them in the Keychain).

    // Blastr
    val blastrRelaysFile: String = "relays_blastr.json",
    // Broadcast relays an install saved before 2026-10-31 reads back when the
    // key is absent (defaults are not encoded), so this stays the old three.
    // New installs start on the five read relays: see [newInstall].
    val blastrRelays: List<String> = listOf(
        "wss://relay.btcforplebs.com",
        "wss://relay.damus.io",
        "wss://relay.snort.social",
    ),

    // DM Relays — the Go relay merges these with importSeedRelays for the
    // inbox tagged-event (#p = owner) subscription. Was hardcoded empty on
    // Android, so tagged notes on relays not in importSeedRelays never
    // reached the inbox. Mirrors iOS HavenConfig.dmRelays. relay.damus.io
    // replaced nos.lol (2026-10-12, see [DeadRelays]) and stays in the default
    // (see [DEFAULT_DM_RELAYS]).
    val dmRelays: List<String> = DEFAULT_DM_RELAYS,
    /**
     * When [dmRelays] last changed, in Unix seconds: the created_at of a
     * published kind 10050 this device adopted, or the time this device
     * published its own. null = never set, which any published list beats.
     */
    val dmRelaysUpdatedAt: Long? = null,
    /**
     * When the read and write lists ([feedRelays], [blastrRelays]) last
     * changed, in Unix seconds: a Save in Settings > Relays, or the
     * created_at of the owner's published kind 10002 this device adopted.
     * null = never set. See [OwnRelayList].
     */
    val relayListUpdatedAt: Long? = null,
    /**
     * When a Save in Settings > Relays kept a Read/Write edit on this device only
     * (the published list wasn't known), in Unix seconds. Only this lets the
     * device's lists go over the published one there ([RelayDraft.overlays]);
     * cleared when a 10002 is published or adopted. [dmRelaysHeldAt]: same for DMs.
     */
    val relayListHeldAt: Long? = null,
    val dmRelaysHeldAt: Long? = null,
    /** Never connect: published as the blocked relay list (NIP-51 kind 10006). See [RelayBlocklist]. */
    val blockedRelays: List<String> = emptyList(),

    // Relay URLs. nos.lol and nostr.mom were dropped and relay.damus.io and
    // relay.snort.social added on 2026-10-12 (see [DeadRelays]).
    val inboxRelays: List<String>? = DEFAULT_READ_RELAYS,
    val feedRelays: List<String>? = DEFAULT_READ_RELAYS,

    // Haven Relay (wss:// URL to a remote Haven relay to sync missed notes)
    val macRelayURL: String = "",
    /** The desktop Vaults (plan §2.1) and the slot value they last took in; see HavenConfigDesktopVaults.kt. */
    @kotlinx.serialization.Serializable(with = LossyDesktopVaultList::class)
    val desktopVaults: List<DesktopVault> = emptyList(),
    val desktopVaultsSlot: String? = null,
    /** Addresses of Vaults deleted on Desktop Vaults ([DesktopVaultsEditing.removedKeys]), so the slot or a paired Mac doesn't bring them back. */
    val desktopVaultsRemoved: List<String> = emptyList(),

    // FIPS mesh. The preference only; the identity itself is a private key and
    // lives in CredentialStore, not in this file, which is plaintext JSON.
    val fipsMeshEnabled: Boolean = false,

    // Offer this device's relay (and the Blossom server sharing its port) to
    // mesh peers. Separate from fipsMeshEnabled, and off by default: being
    // findable on the mesh and being reachable are different decisions.
    val fipsShareRelay: Boolean = false,

    // Npubs allowed to reach this device over the mesh. Nobody else can.
    val fipsPeers: List<String> = emptyList(),

    // The owner's other device (a kiosk phone) that also gets their posts and
    // media over the mesh: its mesh npub, from their 10063. Null for none.
    val homeVaultNpub: String? = null,

    // Your Devices › Keep a full copy on this phone (multi-Mac rules §3). Null = on, for new and existing phones
    // (Logen's pick 1); only turning it off stores false (YourDevicesRules.keepsFullCopy). Mobile vault mode keeps a
    // full copy whatever this says. iOS HavenConfig.keepFullCopy.
    val keepFullCopy: Boolean? = null,
    // Under it: catch-up moves files on Wi-Fi only. Null = on. iOS HavenConfig.fullCopyWifiOnly.
    val fullCopyWifiOnly: Boolean? = null,

    // Mesh vaults the owner chose on Media Servers to add to (or take off) their
    // 10063. Nothing else changes the mesh entries there: linking or removing a
    // vault does not (Logen 2026-11-08). Cleared once the list goes out.
    val serverListAddMesh: List<String> = emptyList(),
    val serverListDropMesh: List<String> = emptyList(),

    // What strangers on the mesh pulled from this phone today, across sessions and
    // app launches (KioskDailyBudget). Not reset by switching sharing off and on.
    val fipsStrangersBudget: com.nostrvault.fips.KioskDailyBudget = com.nostrvault.fips.KioskDailyBudget(),

    // The FIPS Mesh screen's own settings: device names and roles, sharing
    // choices, finder relays and middle server.
    val fipsMesh: com.nostrvault.fips.FipsMeshSettings = com.nostrvault.fips.FipsMeshSettings(),

    // Blossom
    val blossomMirrors: List<String> = emptyList(),
    /**
     * When [blossomMirrors] last changed, in Unix seconds: the created_at of
     * a published kind 10063 this device adopted, or the time it was edited
     * here. null = never set, which any published list beats.
     */
    val blossomMirrorsUpdatedAt: Long? = null,
    /** Download own media from the Blossom mirrors when the Media tab opens (iOS autoMirrorMedia). */
    val autoMirrorMedia: Boolean = false,
    /**
     * Picking a nostr.build GIF downloads it and uploads it to your own Blossom
     * servers with the note, instead of posting nostr.build's link. iOS
     * saveGifsToBlossom; off by default.
     */
    val saveGifsToBlossom: Boolean = false,

    // Paths (set at runtime by app)
    val relayDataDir: String? = null,
    val appSupportDir: String? = null,

    // NIP-29 Groups (serialized as list of {relayURL, groupId, displayName})
    val joinedGroups: List<JoinedGroupConfig>? = null,

    // NWC (Nostr Wallet Connect)
    val nwcURI: String? = null,
    /** Which app [nwcURI] came from ("zeus" from Paste link from Zeus), for the copy; null = unknown. */
    val nwcWalletApp: String? = null,
    val defaultZapAmount: Int = 21, // sats


    // Bitcoin (BIP-341 taproot address derived from the Nostr keypair)
    val showBitcoinWallet: Boolean = false,

    // Appearance
    val themeColor: String = "orange",
    val textSizeScale: Float = 1.0f,
    /** Settings > Appearance > Mode: "dark", "light" or "system" (match the phone). Dark by default. */
    val appearanceMode: String = "dark",
    /** OLED black is the only appearance now; the Appearance toggle is gone. */
    val oledMode: Boolean = true,
    /**
     * FeedLayoutMode.storageKey per feed. A retired "condensed" is rewritten
     * as expanded on load (ConfigStore). Mirrors iOS HavenConfig.feedLayoutModes.
     */
    val feedLayoutModes: Map<String, String> = emptyMap(),
    val noteDetailExpandedEngagement: Boolean = false,
    val defaultReactionEmoji: String = "+",
    // When true, likes/reactions are removed from the UI entirely; zaps become the
    // primary engagement + notification signal. Mirrors iOS HavenConfig.zapsOnlyMode.
    val zapsOnlyMode: Boolean = false,
    // When true, the bottom tab bar stays fully expanded and never shrinks/hides
    // on scroll. Mirrors iOS HavenConfig.disableTabBarAnimation.
    val disableTabBarAnimation: Boolean = false,
    /**
     * Retired with Compact View (2026-11-11): no screen reads or sets it.
     * MainActivity still hands it to FeedLineLimits, which ignores it; drop
     * both once the in-flight change to MainActivity has landed.
     */
    val compactLineLimit: Int = 3,
    /** Lines a thread's root shows in Threaded View; replies show one fewer. Mirrors iOS. */
    val threadedLineLimit: Int = 5,
    /** Retired (NV 3.5 media engine): videos never autoplay and no screen reads it. Kept so old configs parse. */
    val autoplayVideos: Boolean = true,
    /**
     * New posts join the feed on their own while you are at the top, instead
     * of waiting behind the "New Posts" pill. Off by default. Mirrors iOS
     * HavenConfig.autoLoadNewPosts.
     */
    val autoLoadNewPosts: Boolean = false,
    /**
     * Following also asks the public relays (FeedOutboxPlan.PUBLIC_FALLBACK_RELAYS)
     * for follows with no relay list. On by default (Logen 2026-12-11);
     * Settings › Feed turns it off. Mirrors iOS and web.
     */
    val followingPublicFallback: Boolean = true,
    /**
     * Set once [followingPublicFallback] was turned on for everyone
     * (2026-12-11). Mirrors iOS HavenConfig.followingPublicRelaysOnV1.
     */
    val followingPublicFallbackOnV1: Boolean = false,
    /** Reposts in the feed. Mirrors iOS HavenConfig.showReposts. */
    val showReposts: Boolean = true,
    /** Replies in the feed. Mirrors iOS HavenConfig.showReplies. */
    val showReplies: Boolean = true,
    /**
     * Set once replies were turned back on after the "condensed" loop (11/14) kept switching them off. A config
     * without it gets replies on once. Mirrors iOS HavenConfig.repliesBackOnV1.
     */
    val repliesBackOnV1: Boolean = false,
    /**
     * The floating "New Posts" pill over the feed. Off, waiting posts load on
     * pull-to-refresh (or by themselves at the top with Auto-Load). On by
     * default. Mirrors iOS HavenConfig.showNewPostsPill.
     */
    val showNewPostsPill: Boolean = true,
    /**
     * Appearance → "Hide Nostr Vault logo on posts": hides NostrVaultBadge, the
     * vault mark beside the author's name on posts sent from Nostr Vault. Off by
     * default, so the logo shows. Mirrors iOS HavenConfig.hideNostrVaultBadge.
     */
    val hideNostrVaultBadge: Boolean = false,
    /**
     * Appearance → Buttons → "Solid Buttons": bars, pills, menus and floating
     * buttons get a solid fill and a clear edge instead of see-through glass
     * (ui/theme/SolidChrome). Off by default. Mirrors iOS HavenConfig.solidButtons.
     */
    val solidButtons: Boolean = false,
    /**
     * Before 3.5, Appearance → Post buttons: an emoji text field where ⚡️ put
     * a zap button on posts (default ⚡️ on Android). Kept only so an older
     * config seeds [zapButtons] once ([zapButtonsOn]); nothing writes it now.
     */
    val postButtons: String = DEFAULT_POST_BUTTONS,
    /**
     * Wallet › Zaps › "Zap buttons on posts". Null in a config from before
     * 3.5: read the old [postButtons] instead ([zapButtonsOn]). Bolts show only
     * when this is on and a wallet can pay ([com.nostrvault.service.WalletStatus]).
     */
    val zapButtons: Boolean? = null,
    /**
     * The one-time turn-on when the first wallet connects is used up: it
     * happened, or the user set the switch. Null in an older config
     * ([zapButtonsAutoOnSettled]).
     */
    val zapButtonsAutoOnDone: Boolean? = null,
    /**
     * Appearance → Posts: "carded" (each post on its own card, the default) or
     * "uncarded" (posts flat, edge to edge, a glowing accent line between).
     * Read through [com.nostrvault.ui.components.PostStyle.from]. Same key and
     * values as iOS and web.
     */
    val postStyle: String = "carded",
    /** ISO 639-1 codes the Global feed is narrowed to. Empty shows every language. Mirrors iOS. */
    val globalFeedLanguages: List<String> = emptyList(),
    /** Global (and Media's Global) shows everyone, not only your Web of Trust. Off by default. Mirrors iOS. */
    val globalShowsEveryone: Boolean = false,
    /**
     * Settings › Feed › Reach: a feed's key (iOS FeedMode raw value) to a
     * reach's stored word ([com.nostrvault.data.model.FeedReach]). Missing
     * is the feed's default. Mirrors iOS `feedReach`.
     */
    val feedReach: Map<String, String> = emptyMap(),
    /**
     * Settings › Feed › Discovery Reach: the shown score (0-100) Underrated and
     * Discover admit from the desktop Vault's rank. Null: the rank file's own
     * starting bar ([com.nostrvault.data.model.DiscoveryReach.bar]). Mirrors iOS `discoveryBar`.
     */
    val discoveryBar: Double? = null,
    /**
     * Settings › Who Can Reach You › Message requests: how many hops out a
     * DM sender may be and still reach the inbox (1-5, default 2). Everyone
     * further goes to Requests ([com.nostrvault.data.model.DMTrust.trustedWithin]).
     * App-side only: the relay's Follow Distance gate is separate.
     */
    val dmTrustHops: Int = com.nostrvault.data.model.DMTrust.DEFAULT_HOPS,
    /** A "Translate" button under notes written in another language (on-device, Mozilla Bergamot). On by default. */
    val showTranslateButton: Boolean = true,
    /** ISO 639-1 code notes translate into. Empty follows the device language. */
    val translateTargetLanguage: String = "",

    // Performance
    val prefetchAvatars: Boolean = true,

    // Settings > Privacy (iOS HavenConfig). Both reach a third party with a request signed by your key, so both start off.
    /** Ask Vertex (relay.vertexlab.io) for follower counts when a profile opens. */
    val vertexLookups: Boolean = false,
    /** Ask Fanfares for a gated article's key when it shows, not only on a tap. */
    val fanfaresAutoCheck: Boolean = false,

    // Advanced / media (client-side; not sent to the Go relay)
    /** Settings › Feed › Low Data: "auto" (metered or Data Saver), "on" or "off" (MediaPolicy.LowDataMode). */
    val lowDataMode: String = "auto",
    val disableMediaCache: Boolean = false,
    val cacheTTLDays: Int = 3, // 0 = never evict
    /**
     * Settings > Media & Cache > Upload Quality (Logen 2026-11-26): "standard" shrinks photos and
     * videos for notes, share, live chat and DMs; "original" sends them as they are. Location is
     * removed either way. The Media tab always sends originals. See UploadQuality.
     */
    val uploadQuality: String = "standard",
    val autoStartRelay: Boolean = true,

    // External relay (Android only). Some users keep the client and their
    // relay/Blossom server in separate apps for sandboxing (e.g. Citrine on
    // the same phone), or run their own relay elsewhere (Nostr Vault for Mac
    // on a domain). When on, the embedded relay never starts and every
    // read, write and upload that targeted it goes to these URLs instead.
    val useExternalRelay: Boolean = false,
    val externalRelayURL: String = "",
    val externalBlossomURL: String = "",
    /**
     * Load Blossom media through a local Blossom cache app (Morganite on
     * 127.0.0.1:24242) when one is running. See LocalBlossomCache.
     */
    val useLocalBlossomCache: Boolean = true,

    // Notifications. These drive the on-device notifications the embedded
    // relay generates; there is no push server. The APNs forwarder that
    // pushServerURL used to point at was deleted in cd604a3 — it only ever
    // spoke APNs and had no clients left.
    val enablePushNotifications: Boolean = false,
    /** "New Notes in Your Feed": one summary per absence of 2h+ (iOS enableFeedNotifications). */
    val enableFeedNotifications: Boolean = false,
    /**
     * Off: a note, like, zap or repost from one of your accounts on this
     * device that tags another of them makes no Vault line, no count, no dot
     * and no alert (iOS notifyOwnAccountTags).
     */
    val notifyOwnAccountTags: Boolean = false,
    /**
     * DM notifications show the message text. Off by default (Logen,
     * 2026-11-12): sender only. A config saved before the setting existed
     * decodes to off; a saved choice is kept (iOS showDMTextInNotifications).
     */
    val showDMTextInNotifications: Boolean = false,
    /** The picked notification sound's name (iOS notificationSoundName); see NotificationSound. */
    val notificationSoundName: String = "Chime",
    val pushNotifyMentions: Boolean = true,
    val pushNotifyReplies: Boolean = true,
    val pushNotifyDMs: Boolean = true,
    val pushNotifyZaps: Boolean = true,
    val pushNotifyReactions: Boolean = false,
    val pushNotifyReposts: Boolean = false,
    /**
     * Someone new follows you. The per-account toggle lives in
     * [PushPrefs.follows]; this is the global fallback for an account with no
     * stored entry, which [pushPrefsFor] used to leave out entirely — so the
     * global switch could not turn new-follower notifications off at all.
     */
    val pushNotifyFollows: Boolean = true,
    /** The one notification question has been answered (NotificationAsk); don't ask again. */
    val notificationPermissionAsked: Boolean = false,
    /** Setup just finished and the notification question is still to come,
     *  once the main screen shows (NotificationAsk). Never set on an upgrade,
     *  so a later launch never asks cold. */
    val notificationAskPending: Boolean = false,
    // Per-account push preferences (mirrors iOS). Master enable + server URL
    // stay global above; each account keeps its own per-type toggles. Falls
    // back to the global flags for accounts without an entry (back-compat).
    val pushPrefsPerAccount: Map<String, PushPrefs> = emptyMap(),

    // Search
    val recentSearches: List<String> = emptyList(),
    /**
     * NIP-50 relays Global search queries. Null = never edited, use
     * [DEFAULT_SEARCH_RELAYS] (so a later change to the defaults reaches
     * everyone who has not customised the list); an empty list is a real
     * choice and is kept. Per device, like the rest of config.json.
     */
    val searchRelays: List<String>? = null,
) {
    /** The search relays in effect: the user's list, or the defaults. */
    val activeSearchRelays: List<String>
        get() = searchRelays ?: com.nostrvault.data.model.DEFAULT_SEARCH_RELAYS

    /** Loopback port the FIPS mesh forwards to. The relay serves blob reads
     *  there and nothing else, so mesh peers never reach the relay itself. */
    val meshPort: Int
        get() = relayPort + 1

    companion object {
        /**
         * New installs open the timeline feeds in Threaded View (iOS
         * e3decc63, Logen 2026-10-08). Not the [feedLayoutModes] default:
         * config.json leaves out values equal to their default, so a saved
         * config from before this setting reads back without the key and
         * would jump to Threaded View. Only a config that never existed
         * gets it ([newInstall]); saved ones open expanded.
         */
        val NEW_INSTALL_FEED_LAYOUTS: Map<String, String> = listOf(
            com.nostrvault.data.model.FeedMode.FOLLOWING,
            com.nostrvault.data.model.FeedMode.DISCOVERY,
            com.nostrvault.data.model.FeedMode.GLOBAL,
            com.nostrvault.data.model.FeedMode.HASHTAGS,
            com.nostrvault.data.model.FeedMode.POPULAR,
            com.nostrvault.data.model.FeedMode.CATCH_UP,
            com.nostrvault.data.model.FeedMode.UNDERRATED,
        ).associate { it.name to com.nostrvault.data.model.FeedLayoutMode.THREADED.storageKey }

        const val DEFAULT_POST_BUTTONS = "⚡️"

        /** Whether [postButtons] holds ⚡️ (the emoji keyboard sends U+26A1 U+FE0F; a bare ⚡ counts too). */
        fun postButtonsShowZap(value: String): Boolean = value.contains('\u26A1')

        /** The config for an install with none saved yet (or just reset). */
        /**
         * A brand-new install: My posts, Mentions and Messages all on the
         * recommended relays ([RelayMatrix.recommendedRelays], Logen
         * 2026-11-29), so the starter kind 10002 lists them with no marker.
         * Set here, not as the field defaults: a list equal to its field's
         * default is never written to config.json, so changing those would
         * quietly change every upgrader's lists ([DEFAULT_READ_RELAYS]).
         */
        fun newInstall(): HavenConfig = HavenConfig(
            feedLayoutModes = NEW_INSTALL_FEED_LAYOUTS,
            inboxRelays = RelayMatrix.recommendedRelays,
            feedRelays = RelayMatrix.recommendedRelays,
            blastrRelays = RelayMatrix.recommendedRelays,
            dmRelays = RelayMatrix.recommendedRelays,
            // Off until the first wallet connects, which turns it on once.
            zapButtons = false,
            zapButtonsAutoOnDone = false,
        )

        /**
         * The field defaults for inbox/feed relays, kept for upgraders whose
         * config.json stores no list (equal to this). New installs start on
         * [RelayMatrix.recommendedRelays] instead. Every entry answered a handshake from
         * this network on 2026-10-12; keep it that way, since several features
         * ask only the first three (see [DeadRelays]). Same list and order as
         * iOS feedRelays, so take(3) reaches the same three relays on both.
         * nostr-pub.wellorder.net dropped 2026-11-12 (dead); saved lists keep it.
         */
        val DEFAULT_READ_RELAYS: List<String> = listOf(
            "wss://relay.primal.net",
            "wss://relay.damus.io",
            "wss://relay.snort.social",
            "wss://relay.btcforplebs.com",
            )

        /**
         * Default DM (kind 10050) relays. Same as iOS. relay.damus.io stays:
         * config.json does not store a list equal to this default, so an
         * upgrader whose published 10050 names damus would stop reading it.
         */
        val DEFAULT_DM_RELAYS: List<String> = listOf(
            "wss://relay.primal.net",
            "wss://relay.damus.io",
            "wss://relay.btcforplebs.com",
        )
    }


    /** Computed local relay WebSocket URL.
     *  Always uses ws:// for localhost since the local relay runs without TLS.
     *  Handles persisted configs that still have wss://127.0.0.1. */
    val nostrURL: String?
        get() {
            if (ownerNpub.isEmpty()) return null
            if (useExternalRelay) return normalizeExternalRelayURL(externalRelayURL)
            // Local relay runs without TLS; convert any persisted wss:// to ws://
            return relayURL
                .replace("wss://127.0.0.1", "ws://127.0.0.1")
                .replace("wss://localhost", "ws://localhost")
        }

    /**
     * One of the embedded relay's sub-relays (`inbox`, `chat`, `private`,
     * `feed`). An external relay is a single endpoint with no such paths, so
     * every sub-relay collapses onto its base URL.
     */
    fun localRelayURL(path: String): String? {
        val base = nostrURL ?: return null
        return if (useExternalRelay) base else "${base.trimEnd('/')}/$path"
    }

    /** Computed local inbox relay URL. */
    val localInboxURL: String?
        get() = localRelayURL("inbox")

    /** Base URL of the Blossom server the app stores media on first. */
    val localBlossomBaseURL: String?
        get() = if (useExternalRelay) {
            normalizeExternalBlossomURL(externalBlossomURL)
        } else {
            // Android relay runs without TLS (HAVEN_ENABLE_TLS=0), so plain HTTP.
            "http://localhost:$relayPort"
        }

    // ── Haven Relay Derived URLs ──────────────────────────────────

    /**
     * Strips any scheme and trailing slashes from macRelayURL to give the bare host[:port].
     * Empty for a mesh npub (`npub1…`, `nostr:npub1…`, `fipsmesh://npub1…/`): that
     * Mac has no address anyone else can use, and the relay reaches it through
     * FIPS ([MacSync.macRelayURL]). Same as iOS HavenConfig.macRelayNormalizedBase.
     */
    val macRelayNormalizedBase: String
        get() {
            // The slot only while a Vault still has its address (P7): a deleted Vault's slot counts as empty everywhere.
            val slot = macRelayURLInEffect
            if (com.nostrvault.fips.HomeVaultRules.meshNpubFromInput(slot) != null) return ""
            var url = slot.trim()
            for (scheme in listOf("wss://", "ws://", "https://", "http://")) {
                if (url.lowercase().startsWith(scheme)) {
                    url = url.drop(scheme.length)
                }
            }
            while (url.endsWith("/")) url = url.dropLast(1)
            // Reject hostnames with spaces or other invalid characters
            if (url.contains(' ') || url.isEmpty()) return ""
            return url
        }

    /** Always returns the wss:// form of macRelayURL (empty string if macRelayURL is empty). */
    val macRelayWssURL: String
        get() = macRelayNormalizedBase.let { if (it.isEmpty()) "" else "wss://$it" }

    /** Always returns the https:// form of macRelayURL (empty string if macRelayURL is empty). */
    val macRelayHttpsURL: String
        get() = macRelayNormalizedBase.let { if (it.isEmpty()) "" else "https://$it" }

    /**
     * The owner's always-on Haven inboxes as DM relays: every HTTPS desktop Vault's, in Desktop Vaults order (P6,
     * §2.2 rule 2; it was the one Mac relay's). See [DesktopVaultsRules.dmInboxURLs].
     */
    val ownHavenDMInboxURLs: List<String>
        get() = desktopVaultDMInboxURLs.map(DMInbox::normalizedRelayURL)

    /** The first of [ownHavenDMInboxURLs], or "": the one pinned at the top of Settings › Relays. */
    val ownHavenDMInboxURL: String
        get() = ownHavenDMInboxURLs.firstOrNull().orEmpty()

    /** The one DM inbox list: the Haven inboxes first, then [dmRelays]. */
    val dmInboxRelays: List<String>
        get() = DMInbox.merged(ownHavenDMInboxURLs, dmRelays)

    // ── Active Relay Lists (with Haven relay prepended) ───────────

    /** Active inbox/feed relays (user-configured or defaults). */
    val activeInboxRelays: List<String>
        get() = activeAddedAccount?.let { relayListsFor(it).read ?: DEFAULT_READ_RELAYS } ?: (inboxRelays ?: DEFAULT_READ_RELAYS)

    /**
     * The active account's own Read list, no Vaults added: the owner's feed list (or setup's inbox list), an added
     * account's own ([AccountRelayLists], #3939), the read defaults when it has none.
     */
    val activeReadList: List<String>
        get() = activeAddedAccount?.let { relayListsFor(it).read ?: DEFAULT_READ_RELAYS } ?: (feedRelays ?: activeInboxRelays)

    /** The active account's own Write list, no Vaults added (#3939). */
    val activeWriteList: List<String>
        get() = activeAddedAccount?.let { relayListsFor(it).write } ?: blastrRelays

    /** Active feed relays, with every HTTPS desktop Vault first. The active account's own (#3939). */
    val activeFeedRelays: List<String>
        get() = DesktopVaultsRules.withVaultsFirst(activeReadList, desktopVaultWssURLs)

    /**
     * Active blastr relays, with every HTTPS desktop Vault first. The active account's own (#3939); an added account
     * gets the Vaults marked `?pulled=1` ([addedAccountBlastrRelays], Tron review of #3944, M3).
     */
    val activeBlastrRelays: List<String>
        get() = addedAccountBlastrRelays() ?: DesktopVaultsRules.withVaultsFirst(
            activeWriteList.ifEmpty { RelayConfiguration.FALLBACK_WRITE_RELAYS },
            desktopVaultWssURLs,
        )

    /**
     * The relays features read other people's events from: the feed relays
     * (Haven relay first), or [RelayConfiguration.FALLBACK_RELAYS] when there
     * are none. Ask this rather than building a list per feature.
     */
    val readRelays: List<String>
        get() = activeFeedRelays.ifEmpty { RelayConfiguration.FALLBACK_RELAYS }

    /**
     * The relays the owner's events are sent to: the broadcast relays (Haven
     * relay first), or [RelayConfiguration.FALLBACK_WRITE_RELAYS] when there are none.
     */
    val writeRelays: List<String>
        get() = activeBlastrRelays.ifEmpty { RelayConfiguration.FALLBACK_WRITE_RELAYS }

    /**
     * Kind 10002 tags: the Haven relay, then the Read relays (the feed list,
     * or the setup wizard's inbox list when the feed list was never set) and
     * the Write relays. See [PublicRelayList].
     */
    val publicRelayListTags: List<List<String>>
        get() = PublicRelayList.tags(
            ownRelays = listOf(macRelayWssURL),
            read = feedRelays ?: activeInboxRelays,
            write = blastrRelays,
        )

    /** What the vault reads from: the owner's read and write relays plus their own extra importing picks. No hidden seed list ([VaultSeedRelays]). */
    val vaultSeedRelays: List<String>
        get() = VaultSeedRelays.vaultSeeds(feedRelays ?: activeInboxRelays, blastrRelays, importSeedRelays)

    /** Active import seed relays, with every HTTPS desktop Vault first. */
    val activeImportSeedRelays: List<String>
        get() = DesktopVaultsRules.withVaultsFirst(vaultSeedRelays, desktopVaultWssURLs)

    /** Active blossom mirror servers, with every HTTPS desktop Vault first. */
    val activeBlossomMirrors: List<String>
        get() = DesktopVaultsRules.withVaultsFirst(blossomMirrors.mapNotNull { blossomUploadServer(it) }.distinct(), desktopVaultHttpsURLs)

    /**
     * Where a blob delete goes: the home vault (when [includeHomeVault]), the
     * configured mirrors, the servers on the owner's kind 10063 ([published])
     * and the server in the photo's own URL, each once. Deleting only from
     * [activeBlossomMirrors] left the file on a 10063 server never adopted, a
     * mirror since removed, or the host the photo was posted from, and
     * "Delete from mirrors" also hit the home Mac (Tim, 2026-10-31).
     *
     * Left out always: non-HTTP entries and `.fips` hosts (the mesh carries
     * reads only, and a `.fips` name must never reach DNS: [FipsHostGuard]).
     * A loopback photo URL is this phone's own vault, which
     * [BlossomService.deleteFromLocal] deletes from, so its host is not added.
     *
     * "Delete from mirrors" never targets the owner's own vaults, under any
     * name: every HTTPS desktop Vault, and every server only a home network can reach
     * (LAN and Tailscale addresses, `.local`, loopback). A plain-http public host is
     * a mirror asked over https, as on iOS ([httpsForPublicHost]). The 10063
     * keeps other devices' entries, so a Mac this phone knows by another name
     * still showed up there and got the delete; if it held the last copy, the
     * photo was gone (Tron ship check, 2026-10-31). A public name for another
     * device's vault is caught by [BlossomService.deleteFromServers], which
     * asks each server who runs it before deleting.
     */
    fun blossomDeleteTargets(published: List<String>, photoUrl: String?, includeHomeVault: Boolean): List<String> {
        // The slot is kept a home too until P7 retires it, so a lost Vault list can never send a delete to the owner's Mac (Tron M1, #2500).
        val homes = (desktopVaultHttpsURLs + macRelayHttpsURL).filter(String::isNotEmpty).distinct()
        // The same address typed with its default port is the same server.
        fun key(origin: String) = serverKey(origin).removeSuffix(if (origin.startsWith("https")) ":443" else ":80")
        val homeKeys = homes.mapNotNull { blossomOrigin(it)?.let(::key) }.toSet()
        val candidates = homes +
            (blossomMirrors + published).mapNotNull { blossomUploadServer(it) } +
            listOfNotNull(photoUrl?.let(::blossomOrigin)?.takeUnless(::isLoopbackServer))
        val seen = mutableSetOf<String>()
        return candidates.mapNotNull { it.trim().takeIf(String::isNotEmpty)?.let(::httpsForPublicHost) }.filter { server ->
            val origin = blossomOrigin(server) ?: return@filter false
            if (com.nostrvault.fips.FipsHostGuard.isFipsHost(java.net.URI(origin).host)) return@filter false
            if (!includeHomeVault && (key(origin) in homeKeys || !com.nostrvault.fips.HomeVaultRules.isPublicServer(origin))) {
                return@filter false
            }
            seen.add(serverKey(server))
        }
    }

    /** Full account roster: owner first, then any added accounts (deduped). */
    fun allAccountNpubs(): List<String> =
        (listOf(ownerNpub) + accountNpubs)
            .filter { it.isNotEmpty() }
            .distinct()

    /** Per-account signing mode, defaulting sensibly. */
    fun signingMode(forNpub: String): String {
        accountSigningModes[forNpub]?.let { return it }
        return if (forNpub == ownerNpub) signingMode else "local"
    }

    /** NIP-46 bunker config for the given account, if configured. */
    fun bunkerConfig(forNpub: String): AccountBunkerConfig? =
        accountBunkerConfigs[forNpub]?.takeIf { it.isConfigured }

    /** Current signing mode for the active account (resolves per-account state). */
    fun activeSigningMode(): String = effectiveSigningMode(activeOrOwnerNpub())

    /**
     * The signing mode [npub] actually signs with: its chosen mode, with
     * nip46 only when a bunker is configured for it. Owner-forced events use
     * this for the owner, never the active account's mode (#168 parity).
     */
    fun effectiveSigningMode(npub: String): String {
        when (accountSigningModes[npub]) {
            "nip46" -> if (bunkerConfig(npub) != null) return "nip46"
            "amber" -> return "amber"
            "local" -> return "local"
        }
        if (bunkerConfig(npub) != null) return "nip46"
        // Legacy single-owner fallback.
        if (npub == ownerNpub) return signingMode
        return "local"
    }

    /** The "Zap buttons on posts" switch; an older config reads ⚡ in [postButtons]. */
    fun zapButtonsOn(): Boolean = zapButtons ?: postButtonsShowZap(postButtons)

    /**
     * Whether the one-time turn-on is used up. An older config counts it used
     * when the user had already edited Post buttons away from the default, so
     * someone who removed ⚡️ never gets it back by connecting a wallet.
     */
    fun zapButtonsAutoOnSettled(): Boolean =
        zapButtonsAutoOnDone ?: (zapButtons != null || postButtons != DEFAULT_POST_BUTTONS)

    /** The user set the switch: that choice stands, and auto-on never overrides it. */
    fun withZapButtons(on: Boolean): HavenConfig = copy(zapButtons = on, zapButtonsAutoOnDone = true)

    /** A wallet was just connected: turn zap buttons on, once ever. */
    fun withWalletConnected(): HavenConfig =
        if (zapButtonsAutoOnSettled()) this else copy(zapButtons = true, zapButtonsAutoOnDone = true)

    /** The npub of the currently-active account, falling back to the owner. */
    fun activeOrOwnerNpub(): String {
        val active = activeAccountNpub?.trim().orEmpty()
        return active.ifEmpty { ownerNpub }
    }

    /** Blocked npubs for the active account, falling back to the legacy flat list. */
    fun blockedForActiveAccount(): List<String> = blockedFor(activeOrOwnerNpub())

    /**
     * Every npub blocked on any account, combined. The relay's blacklist is
     * global, not per-account: a block on any account stops the relay storing
     * and notifying about that person for every account on this device.
     * iOS: HavenConfig.allBlockedNpubsAcrossAccounts.
     */
    fun allBlockedNpubsAcrossAccounts(): List<String> =
        (blockedNpubsPerAccount.values.flatten() + privateBlockedNpubsPerAccount.values.flatten() + blockedNpubs.orEmpty())
            .map { it.trim() }.filter { it.isNotEmpty() }.distinct().sorted()

    /**
     * Blocked npubs for one account. Only the owner falls back to the legacy
     * flat list, while it has no list of its own: the legacy list is the
     * owner's, and another account showing it copied it into that account's
     * own list and published it as that account's mute list.
     * iOS: ConfigService.blockedHexPubkeys(forAccount:).
     */
    fun blockedFor(npub: String): List<String> =
        (publicBlockedFor(npub) + privateBlockedNpubsPerAccount[npub].orEmpty()).distinct()

    /**
     * The blocks this device publishes as the "p" tags of [npub]'s mute list:
     * [blockedFor] without the private entries. Block and unblock edit this.
     */
    fun publicBlockedFor(npub: String): List<String> =
        blockedNpubsPerAccount[npub] ?: if (npub == ownerNpub) blockedNpubs.orEmpty() else emptyList()

    /** Per-account push preferences, falling back to the global flags. */
    fun pushPrefsFor(npub: String): PushPrefs =
        pushPrefsPerAccount[npub] ?: PushPrefs(
            mentions = pushNotifyMentions,
            replies = pushNotifyReplies,
            dms = pushNotifyDMs,
            zaps = pushNotifyZaps,
            reactions = pushNotifyReactions,
            reposts = pushNotifyReposts,
            follows = pushNotifyFollows,
        )
}

/** `scheme://host[:port]` of an http(s) URL, or null for anything else. */
internal fun blossomOrigin(url: String): String? {
    val uri = try { java.net.URI(url.trim()) } catch (e: Exception) { return null }
    val scheme = uri.scheme?.lowercase()
    val host = uri.host?.lowercase()
    if ((scheme != "http" && scheme != "https") || host.isNullOrEmpty()) return null
    return "$scheme://$host" + if (uri.port != -1) ":${uri.port}" else ""
}

private fun isLoopbackServer(origin: String): Boolean =
    java.net.URI(origin).host.trim('[', ']') in setOf("localhost", "127.0.0.1", "::1")

/**
 * A plain-http server on a public host, as https: deletes go over https, as on iOS
 * (`BlossomService+Delete` upgrades every non-loopback http mirror). Without it
 * "Delete from media servers" dropped an http mirror as not public, unasked and
 * unreported, so the file stayed there. Home-network, loopback and `.fips` hosts
 * keep http: they are the owner's own vaults.
 */
internal fun httpsForPublicHost(server: String): String {
    if (!server.startsWith("http://", ignoreCase = true)) return server
    val host = try { java.net.URI(server).host?.lowercase()?.trim('[', ']')?.trimEnd('.') } catch (_: Exception) { null }
    if (host.isNullOrEmpty() || host in setOf("localhost", "127.0.0.1", "::1", "0.0.0.0")) return server
    if (host == "fips" || host.endsWith(".fips") || com.nostrvault.relay.DMInbox.isPrivateNetworkHost(host)) return server
    return "https://" + server.substring("http://".length)
}

/** One server, however it was typed: no trailing slash, case-insensitive. */
private fun serverKey(server: String): String = server.trim().trimEnd('/').lowercase()

/**
 * The address to use for a configured Blossom server, or null to skip it. Port
 * of iOS `HavenConfig.blossomUploadServer`.
 *
 * nostr.build's website (`nostr.build`, `<name>.nostr.build`) is not a Blossom
 * server: it answers every upload with its home page. Its Blossom server is
 * `blossom.nostr.build`, which files the upload under the uploader's own
 * `<npub>.blossom.band` link, so people who type their nostr.build address get
 * that server instead of a failed upload. nostr.band's media server is gone
 * (`blossom.nostr.band` is NXDOMAIN, `nostr.band` doesn't accept connections —
 * checked 2026-10-16), so it is skipped rather than timed out on every post.
 */
fun blossomUploadServer(configured: String): String? {
    val trimmed = configured.trim()
    val host = try { java.net.URI(trimmed).host?.lowercase() } catch (e: Exception) { null }
    if (host.isNullOrEmpty()) return trimmed
    if (host == "nostr.band" || host.endsWith(".nostr.band")) return null
    if ((host == "nostr.build" || host.endsWith(".nostr.build")) && host != "blossom.nostr.build") {
        return "https://blossom.nostr.build"
    }
    return trimmed
}
