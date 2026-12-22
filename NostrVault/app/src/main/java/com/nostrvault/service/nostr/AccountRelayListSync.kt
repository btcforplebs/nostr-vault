package com.nostrvault.service

import android.util.Log
import com.nostrvault.BuildConfig
import com.nostrvault.relay.DMInbox
import com.nostrvault.relay.relayListsFor
import com.nostrvault.relay.updatingRelays
import com.nostrvault.service.NostrService.Companion.TAG
import com.nostrvault.service.NostrService.Companion.isLoopbackRelay

/*
 * Relay lists per account (nostr-vault #3939). The owner's lists are the top-level config fields; an added account's
 * are its own entry ([com.nostrvault.relay.AccountRelayLists]). These helpers find which one a pubkey's lists belong
 * to and keep each account's adoption and stamps to its own copy.
 */

/**
 * The npub whose relay lists [hex] owns on this device: the owner's, the active account's, or another added
 * account's. null for anyone else.
 */
internal fun NostrService.accountNpubForHex(hex: String): String? {
    if (hex.isBlank()) return null
    val cfg = configStore.config.value
    if (hex.equals(ownerHexPubkey, ignoreCase = true)) return cfg.ownerNpub
    if (hex.equals(activeHexPubkey, ignoreCase = true)) return cfg.activeOrOwnerNpub()
    return cfg.accountNpubs.firstOrNull { npubToHex(it)?.equals(hex, ignoreCase = true) == true }
}

/** The added account that is active, as (hex, npub), or null while the owner is. */
internal fun NostrService.activeAddedAccount(): Pair<String, String>? {
    val cfg = configStore.config.value
    val npub = cfg.activeOrOwnerNpub()
    val hex = activeHexPubkey
    if (npub == cfg.ownerNpub || hex.isBlank() || hex.equals(ownerHexPubkey, ignoreCase = true)) return null
    return hex to npub
}

/**
 * The DM inbox list this device keeps for [hex]: the owner's with its Haven inboxes first ([com.nostrvault.relay.HavenConfig.dmInboxRelays]),
 * an added account's own DM relays (the owner's Haven inbox only takes the owner's DMs).
 */
internal fun NostrService.deviceDMInbox(hex: String): List<String> {
    val cfg = configStore.config.value
    if (hex.equals(ownerHexPubkey, ignoreCase = true)) return cfg.dmInboxRelays
    return accountNpubForHex(hex)?.let { cfg.relayListsFor(it).dms }.orEmpty()
}

/**
 * Takes [hex]'s newest published DM inbox list (kind 10050) into that account's own copy when it is newer than the
 * copy's stamp ([DMInbox.syncAction]). Never publishes. The owner's path is the one launch always ran.
 */
internal suspend fun NostrService.syncAccountDMInboxList(hex: String, npub: String) {
    if (hex.isBlank()) return
    val local = deviceDMInbox(hex)
    // The owner's as launch always looked it up; an added account's where its relay list is looked up too.
    val ask = if (hex.equals(ownerHexPubkey, ignoreCase = true)) local else relayListLookupRelays(hex)
    val lookup = lookupNewestReplaceable(10050, hex, ask)
    // No relay answered: "none found" is unknown, not empty. A new install
    // of an existing account would otherwise publish the defaults over
    // the real list.
    if (lookup.event == null && !lookup.confirmedNone) {
        Log.w(TAG, "DM inbox sync ${hex.take(8)}: no list found, ${lookup.answered}/${lookup.asked} answered; nothing adopted")
        return
    }
    val newest = lookup.event?.let { profileRepository.parseDMRelayListTags(it.tags) to it.createdAt }
    val published = newest?.first?.filter { !isLoopbackRelay(it) }
    val stamp = configStore.config.value.relayListsFor(npub).dmRelaysUpdatedAt
    val action = DMInbox.syncAction(local, stamp, published, newest?.second)
    if (action == DMInbox.SyncAction.ADOPT && newest != null && published != null) {
        configStore.updateAsync { cfg ->
            cfg.updatingRelays(npub) {
                it.copy(dmRelays = published.ifEmpty { it.dmRelays }, dmRelaysUpdatedAt = newest.second, dmRelaysHeldAt = null)
            }
        }
        if (BuildConfig.DEBUG) Log.i(TAG, "Adopted published DM inbox list for ${hex.take(8)} (${published.size} relays)")
    }
}

/**
 * A relay list (kind 10002) or DM inbox (kind 10050) of one of this device's accounts went out from this app: its
 * created_at becomes that account's stamp, so the copy coming back from the relays isn't adopted over the lists
 * (Save keeps App default rows that the published list leaves out). Only what went out is stamped (#3939 step 4):
 * a Save whose publish was refused leaves the stamp alone. Same as iOS stampOwnRelayListPost.
 */
internal fun NostrService.stampOwnRelayListPost(event: NostrEvent) {
    if (event.kind != 10002 && event.kind != 10050) return
    val npub = accountNpubForHex(event.pubkey) ?: return
    val lists = configStore.config.value.relayListsFor(npub)
    val dm = event.kind == 10050
    if (event.createdAt <= ((if (dm) lists.dmRelaysUpdatedAt else lists.relayListUpdatedAt) ?: 0L)) return
    configStore.update { cfg ->
        cfg.updatingRelays(npub) {
            if (dm) {
                if (event.createdAt > (it.dmRelaysUpdatedAt ?: 0L)) it.copy(dmRelaysUpdatedAt = event.createdAt, dmRelaysHeldAt = null) else it
            } else {
                if (event.createdAt > (it.relayListUpdatedAt ?: 0L)) it.copy(relayListUpdatedAt = event.createdAt, relayListHeldAt = null) else it
            }
        }
    }
}

/**
 * The active added account's own relay list becomes its read and write relays when it is newer than its stamp
 * ([com.nostrvault.relay.OwnRelayList.adopting] on its own copy). Never publishes; the owner's goes through
 * [adoptOwnerRelayList].
 */
internal fun NostrService.adoptAccountRelayList(npub: String, read: List<String>, write: List<String>, createdAt: Long) {
    val now = System.currentTimeMillis() / 1000
    val adopt = { cfg: com.nostrvault.relay.HavenConfig ->
        cfg.updatingRelays(npub) { com.nostrvault.relay.OwnRelayList.adopting(it, read, write, createdAt, now) }
    }
    val current = configStore.config.value
    if (adopt(current) !== current) configStore.update(adopt)
}

/**
 * The repair for phones hit by #3939: [npub]'s own copy is replaced with its published lists ([published], looked up
 * and known), stamped with their created_at and no longer held. Only lists that were found are taken; a side that
 * comes back empty keeps what it had. Returns false when nothing could be taken.
 */
internal fun NostrService.usePublishedRelayLists(npub: String, published: com.nostrvault.relay.RelayDraft.Published): Boolean {
    var changed = false
    configStore.update { cfg ->
        val next = cfg.updatingRelays(npub) { com.nostrvault.relay.RelayListRepair.adopting(it, published) }
        changed = next !== cfg
        next
    }
    return changed
}
