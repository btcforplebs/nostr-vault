package com.nostrvault.relay

import com.nostrvault.fips.PulledInjection
import kotlinx.serialization.Serializable

/**
 * One added account's own relay lists on this device (nostr-vault #3939). The owner's stay in the top-level
 * [HavenConfig] fields (feedRelays, blastrRelays, dmRelays and their stamps), so an owner-only phone has no entry
 * and nothing to migrate. An added account starts with no entry: its lists come from its own published kind 10002 /
 * 10050 ([HavenConfig.updatingRelays] + [OwnRelayList.adopting]), never from the owner's. Before this every account
 * read and edited the owner's one device copy, and a Save on an added account stamped it so the owner's published
 * lists were never adopted again.
 */
@Serializable
data class AccountRelayLists(
    /** Read (feed) relays; null = never set, the app's read defaults. */
    val read: List<String>? = null,
    /** Write (broadcast) relays. */
    val write: List<String> = emptyList(),
    /** DM inbox relays (kind 10050). */
    val dms: List<String> = emptyList(),
    val relayListUpdatedAt: Long? = null,
    val dmRelaysUpdatedAt: Long? = null,
    val relayListHeldAt: Long? = null,
    val dmRelaysHeldAt: Long? = null,
)

/** True for the owner (or "", which means the owner). */
fun HavenConfig.isOwnerAccount(npub: String): Boolean = npub.trim().let { it.isEmpty() || it == ownerNpub }

/** The added account that is active, or null while the owner is. */
internal val HavenConfig.activeAddedAccount: String?
    get() = activeAccountNpub?.trim()?.takeIf { it.isNotEmpty() && it != ownerNpub }

/**
 * Whose lists an event by [authorNpub] goes out on (#3939): the owner's npub for the owner, an added account's own
 * npub for its notes, the active account for anyone else's event (a rebroadcast) or no author. Port of Apple
 * broadcastAccount(forAuthor:).
 */
internal fun HavenConfig.broadcastAccount(authorNpub: String?): String {
    val active = activeAddedAccount ?: ownerNpub
    val key = authorNpub?.trim().orEmpty()
    if (key.isEmpty()) return active
    if (isOwnerAccount(key)) return ownerNpub
    return if (accountNpubs.any { it.trim() == key }) key else active
}

/**
 * Whether this phone's relay and the owner's vaults may send an event by [authorNpub] (Tron review of #3944, M1/M2;
 * Apple ownRelayBlasts(author:)): their blast list is the owner's (`relays_blastr.json` = [HavenConfig.blastrRelays],
 * the vault's `publishForMe`), so only an event that goes out on the owner's lists ([broadcastAccount]). Any other is
 * stored locally through `?pulled=1` and sent by the app alone, on its account's own list.
 */
fun HavenConfig.ownRelayBlasts(authorNpub: String?): Boolean = isOwnerAccount(broadcastAccount(authorNpub))

/** [npub]'s own lists: the owner's from the top-level fields, an added account's entry (empty when it has none). */
fun HavenConfig.relayListsFor(npub: String): AccountRelayLists =
    if (isOwnerAccount(npub)) {
        AccountRelayLists(feedRelays, blastrRelays, dmRelays, relayListUpdatedAt, dmRelaysUpdatedAt, relayListHeldAt, dmRelaysHeldAt)
    } else {
        relayListsPerAccount[npub.trim()] ?: AccountRelayLists()
    }

/**
 * This config with [npub]'s lists in the top-level relay fields, for the code written against them (RelayMatrix,
 * RelayDraft, OwnRelayList). The owner's view is the config itself. An added account's view has no active account,
 * so the active-account accessors read the fields it carries. Write it back with [updatingRelays].
 */
fun HavenConfig.relayView(npub: String): HavenConfig {
    if (isOwnerAccount(npub)) return this
    val lists = relayListsFor(npub)
    return copy(
        activeAccountNpub = null,
        feedRelays = lists.read,
        inboxRelays = lists.read,
        blastrRelays = lists.write,
        dmRelays = lists.dms,
        relayListUpdatedAt = lists.relayListUpdatedAt,
        dmRelaysUpdatedAt = lists.dmRelaysUpdatedAt,
        relayListHeldAt = lists.relayListHeldAt,
        dmRelaysHeldAt = lists.dmRelaysHeldAt,
    )
}

/**
 * [change] applied to [npub]'s lists ([relayView]) and written back to that account only: the owner's top-level
 * fields, or the added account's entry. The device's Search and Import lists are shared, so they come back too.
 * Returns this config itself when [change] changed nothing, or when [npub] is no longer an account here.
 */
fun HavenConfig.updatingRelays(npub: String, change: (HavenConfig) -> HavenConfig): HavenConfig {
    if (isOwnerAccount(npub)) return change(this)
    val key = npub.trim()
    if (key !in accountNpubs) return this
    val view = relayView(key)
    val next = change(view)
    if (next === view) return this
    return copy(
        searchRelays = next.searchRelays,
        importSeedRelays = next.importSeedRelays,
        relayListsPerAccount = relayListsPerAccount + (key to AccountRelayLists(
            read = next.feedRelays,
            write = next.blastrRelays,
            dms = next.dmRelays,
            relayListUpdatedAt = next.relayListUpdatedAt,
            dmRelaysUpdatedAt = next.dmRelaysUpdatedAt,
            relayListHeldAt = next.relayListHeldAt,
            dmRelaysHeldAt = next.dmRelaysHeldAt,
        )),
    )
}

/**
 * [account]'s write relays with every Desktop Vault first (#3939). The owner's top-level list keeps the Vaults plain;
 * an added account's own list carries each Vault marked `?pulled=1` ([PulledInjection]): a Vault is the owner's Mac or
 * box, which would send a plain write on to its own blast list, the owner's (Tron review of #3944, M3; Apple
 * blastrRelays(forAccount:)). Marked, it keeps a copy and sends nothing. A Vault the account lists itself goes in
 * pulled too, never plain. [RelayConfiguration.FALLBACK_WRITE_RELAYS] stand in for an empty list.
 */
fun HavenConfig.blastrRelaysForAccount(account: String): List<String> {
    if (isOwnerAccount(account)) {
        return DesktopVaultsRules.withVaultsFirst(blastrRelays.ifEmpty { RelayConfiguration.FALLBACK_WRITE_RELAYS }, desktopVaultWssURLs)
    }
    val plain = desktopVaultWssURLs.map(RelayMatrix::key).toSet()
    val own = relayListsFor(account).write.filter { RelayMatrix.key(it) !in plain }
    return DesktopVaultsRules.withVaultsFirst(
        own.ifEmpty { RelayConfiguration.FALLBACK_WRITE_RELAYS },
        desktopVaultWssURLs.map(PulledInjection::url),
    )
}

/**
 * The write relays an event by [authorNpub] goes out on (Tron review of #3944, M4; Apple
 * RelayConfiguration.blastrRelays(config:mesh:author:)): its own account's ([broadcastAccount]), whichever account is
 * active, so the owner's lists never go to an added account's relays or the other way round.
 */
fun HavenConfig.blastrRelaysForAuthor(authorNpub: String?): List<String> = blastrRelaysForAccount(broadcastAccount(authorNpub))

/** The active added account's write relays ([blastrRelaysForAccount]); null while the owner is active. */
internal fun HavenConfig.addedAccountBlastrRelays(): List<String>? = activeAddedAccount?.let(::blastrRelaysForAccount)
