package com.nostrvault.ui.navigation

/**
 * Sealed class route definitions for Jetpack Compose Navigation.
 * Matches the iOS tab/screen structure.
 */
sealed class Screen(val route: String) {
    // Bottom nav tabs
    data object Feed : Screen("feed")
    /** The Web of Trust globe centred on you (iOS WOTTabView). */
    data object WOT : Screen("wot")
    /** Your relays as a river (iOS RelaysTabView); not [Relays], their settings page. */
    data object RelayRiver : Screen("relay_river")
    data object DMInbox : Screen("dm_inbox")
    data object Profile : Screen("profile/{pubkey}") {
        fun createRoute(pubkey: String) = "profile/$pubkey"
    }
    /**
     * A profile's Following / Followers lists, open on [tab], with the
     * profile header's numbers: [total] followers ([plus]: a relay count, so
     * "+"; [network]: "in network", else "in web of trust") and [following].
     */
    data object FollowList : Screen("follows/{pubkey}?tab={tab}&total={total}&plus={plus}&following={following}&network={network}") {
        fun createRoute(pubkey: String, tab: String, total: Int?, plus: Boolean, following: Int?, network: Boolean) =
            "follows/$pubkey?tab=$tab&total=${total ?: -1}&plus=$plus&following=${following ?: -1}&network=$network"
    }

    // Detail screens
    /** Reader for a NIP-23 long-form post; the note screen renders kind-1 threads. */
    data object ArticleReader : Screen("article/{noteId}") {
        fun createRoute(noteId: String) = "article/$noteId"
    }
    /** A `nostr:naddr1…` link: resolves the address, then opens the article or post. */
    data object AddressLink : Screen("naddr/{naddr}") {
        fun createRoute(naddr: String) = "naddr/$naddr"
    }
    data object NoteDetail : Screen("note/{noteId}") {
        fun createRoute(noteId: String) = "note/$noteId"
    }
    /** Posts tagged with one hashtag (`#t`), live. [tag] is lowercased, no #. */
    data object HashtagFeed : Screen("hashtag/{tag}") {
        fun createRoute(tag: String) = "hashtag/${android.net.Uri.encode(tag)}"
    }
    data object DMThread : Screen("dm_thread/{pubkey}?draft={draft}") {
        /** [draft] is typed into the message box on open (Message seller). */
        fun createRoute(pubkey: String, draft: String? = null) =
            // Encoded: a room's id (DMRoom) is "room:" and pubkeys with commas.
            android.net.Uri.encode(pubkey).let { if (draft != null) "dm_thread/$it?draft=${android.net.Uri.encode(draft)}" else "dm_thread/$it" }
    }
    data object NewMessage : Screen("new_message?pubkey={pubkey}") {
        fun createRoute(pubkey: String? = null) =
            if (pubkey != null) "new_message?pubkey=$pubkey" else "new_message"
    }
    // NIP-29 groups (groups D3): a group is its relay and its id on that relay.
    data object GroupChat : Screen("group_chat?relay={relay}&id={id}") {
        fun createRoute(ref: com.nostrvault.data.model.groups.GroupRef) =
            "group_chat?relay=${groupArg(ref.relayUrl)}&id=${groupArg(ref.groupId)}"
    }
    data object GroupInfo : Screen("group_info?relay={relay}&id={id}") {
        fun createRoute(ref: com.nostrvault.data.model.groups.GroupRef) =
            "group_info?relay=${groupArg(ref.relayUrl)}&id=${groupArg(ref.groupId)}"
    }
    /** A group relay's page (GroupRelayScreen). */
    data object GroupRelay : Screen("group_relay?relay={relay}") {
        fun createRoute(relayUrl: String) = "group_relay?relay=${groupArg(relayUrl)}"
    }
    data object GroupVoiceRoom : Screen("group_voice?relay={relay}&id={id}") {
        fun createRoute(ref: com.nostrvault.data.model.groups.GroupRef) =
            "group_voice?relay=${groupArg(ref.relayUrl)}&id=${groupArg(ref.groupId)}"
    }
    data object GroupJoin : Screen("group_join?ref={ref}&code={code}") {
        /** [ref]: a group link typed in for you (naddr or host'id); [code]: an invite code from the same link. */
        fun createRoute(ref: String? = null, code: String? = null) = buildString {
            append("group_join")
            val args = listOfNotNull(ref?.let { "ref=${groupArg(it)}" }, code?.let { "code=${groupArg(it)}" })
            if (args.isNotEmpty()) append("?").append(args.joinToString("&"))
        }
    }
    /** A group from a link, before joining (one-tap Join): [ref] is an naddr or host'id, parsed again on arrival. */
    data object GroupPreview : Screen("group_preview?ref={ref}&code={code}") {
        fun createRoute(ref: String, code: String? = null) =
            "group_preview?ref=${groupArg(ref)}" + (code?.let { "&code=${groupArg(it)}" } ?: "")
        fun createRoute(ref: com.nostrvault.data.model.groups.GroupRef) =
            createRoute(com.nostrvault.data.model.groups.GroupLink.naddr(ref))
    }
    data object GroupCreate : Screen("group_create")
    data object GroupEdit : Screen("group_edit?relay={relay}&id={id}") {
        fun createRoute(ref: com.nostrvault.data.model.groups.GroupRef) =
            "group_edit?relay=${groupArg(ref.relayUrl)}&id=${groupArg(ref.groupId)}"
    }
    data object ComposeNote : Screen("compose?replyTo={replyTo}&quoteTo={quoteTo}&draftId={draftId}&text={text}&relays={relays}") {
        fun createRoute(
            replyToNoteId: String? = null,
            quoteToNoteId: String? = null,
            draftId: String? = null,
            /** Prefilled text (Share a song to Nostr). */
            text: String? = null,
            /**
             * The Relays feed's picked relays: the post goes only to these (plan §2e).
             * None picked still goes in the route (as a lone comma), so it can't
             * come out as an ordinary post.
             */
            relays: List<String>? = null,
        ): String {
            val params = mutableListOf<String>()
            replyToNoteId?.let { params.add("replyTo=$it") }
            quoteToNoteId?.let { params.add("quoteTo=$it") }
            draftId?.let { params.add("draftId=$it") }
            text?.let { params.add("text=${android.net.Uri.encode(it)}") }
            relays?.let { params.add("relays=${android.net.Uri.encode(it.joinToString(",").ifEmpty { "," })}") }
            return if (params.isNotEmpty()) "compose?${params.joinToString("&")}" else "compose"
        }
    }
    /** diVine, article or recipe composer; [kind] is a ModeComposerKind route. */
    data object ModeCompose : Screen("compose_mode/{kind}?draft={draft}") {
        /** [draft]: a saved draft to open (the share portal's article clip / recipe). */
        fun createRoute(kind: String, draft: String? = null) =
            if (draft == null) "compose_mode/$kind" else "compose_mode/$kind?draft=${android.net.Uri.encode(draft)}"
    }
    data object Drafts : Screen("drafts")

    // Wallet
    data object Wallet : Screen("wallet")
    /** One tap deeper from the Wallet screen: the NWC wallet's send, receive, history and connection. */
    data object WalletNwc : Screen("wallet/nwc")
    data object BitcoinSweep : Screen("bitcoin_sweep")
    data object BitcoinWallet : Screen("settings/bitcoin")

    // Settings
    data object Settings : Screen("settings")
    data object AppearanceSettings : Screen("settings/appearance")
    /** Which screens sit in the dock, and their order. */
    data object DockSettings : Screen("settings/dock")
    data object FeedSettings : Screen("settings/feed")
    data object TutorialsSettings : Screen("settings/tutorials")
    data object AccountSettings : Screen("settings/accounts")
    data object BlockedSettings : Screen("settings/blocked")
    data object MutedWordsSettings : Screen("settings/muted-words")
    data object RecentlyDeletedSettings : Screen("settings/recently-deleted")
    data object Relays : Screen("settings/relays")
    data object RelaysAdvanced : Screen("settings/relays/advanced")
    /** One relay's page from Settings → Relays: status, sign-in, jobs, log. */
    data object RelayStatus : Screen("settings/relays/relay/{url}") {
        fun createRoute(url: String) = "settings/relays/relay/" + android.net.Uri.encode(url)
    }
    data object BlossomSettings : Screen("settings/blossom")
    data object PowSettings : Screen("settings/pow")
    data object AdvancedSettings : Screen("settings/advanced")
    data object MediaSettings : Screen("settings/media")
    data object MediaUploadQuality : Screen("settings/media/upload_quality")
    data object PrivacySettings : Screen("settings/privacy")
    data object RelayAccessSettings : Screen("settings/relay_access")
    data object ImportSettings : Screen("settings/import")
    data object BackupSettings : Screen("settings/backup")
    data object ListBackup : Screen("settings/list_backup")
    /** List backups, opened at the follow list (the dashboard's "Follow list saved"). */
    data object FollowListBackup : Screen("settings/list_backup/follows")
    data object NotificationSettings : Screen("settings/notifications")
    /**
     * Your devices (RESEARCH NV_V35_DEVICES_DASHBOARD_FLOW §2): the one page for your devices, the link and this phone,
     * one page per device, and More options. Replaced Your Devices, Mesh and Desktop Vaults.
     */
    data object Devices : Screen("settings/devices")
    /** One device: by its device ID, or by its desktop Vault id for a computer reached only at a web address. */
    data object Device : Screen("settings/devices/device?npub={npub}&vault={vault}") {
        fun createRoute(npub: String) = "settings/devices/device?npub=${android.net.Uri.encode(npub)}"
        fun forVault(id: String) = "settings/devices/device?vault=${android.net.Uri.encode(id)}"
    }
    data object DevicesMoreOptions : Screen("settings/devices/more")

    // The old routes, kept for one release as redirects to the pages above (deep links, saved back stacks).
    data object DesktopVaults : Screen("settings/desktop_vaults")
    data object DesktopVaultDetail : Screen("settings/desktop_vaults/vault?id={id}")
    data object YourDevices : Screen("settings/your_devices")
    data object MeshSettings : Screen("settings/mesh")
    data object FipsMeshDevice : Screen("settings/mesh/device/{npub}")
    data object FipsMeshAdvanced : Screen("settings/mesh/advanced")
    /** Vault Dashboard › Your devices › Add a device: the two-scan link. */
    data object PairDevice : Screen("vault/pair_device")

    // Dashboard
    /**
     * The Vault tab: the relay's lists and the Blossom gallery in one, the
     * half picked by [VaultSection]. The route keeps the old Relay tab's name.
     */
    data object Dashboard : Screen("dashboard")
    /** The feed dashboard: your follows' last 24 hours (feed menu > Dashboard). */
    data object FeedDashboard : Screen("feed_dashboard")
    data object LogViewer : Screen("log_viewer")
    data object RelayActivity : Screen("relay_activity")

    /** Review card for what another app shared (`nostrvault://shareportal`). */
    data object SharePortalReview : Screen("share_portal")

    // Setup
    data object SetupWizard : Screen("setup")

    // Media viewer
    data object MediaViewer : Screen("media_viewer/{index}") {
        fun createRoute(index: Int) = "media_viewer/$index"
    }
}

/** Percent-encodes a group route argument (relay, id or link); plain JVM so routes are testable. */
internal fun groupArg(value: String): String = java.net.URLEncoder.encode(value, "UTF-8").replace("+", "%20")
