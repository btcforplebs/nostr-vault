package com.nostrvault.relay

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
