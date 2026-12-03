package com.nostrvault.service.groups

import com.nostrvault.relay.RelayStatusBook

/**
 * The group relays the active account may sign in to (NIP-42): the relays of
 * the groups it is in (its kind 10009, and joins made here) and of a join it
 * asked for right now. `installRelayAuth`'s policy adds them to the account's
 * own lists, so [com.nostrvault.service.RelayAuthResponder] answers their AUTH
 * the way it does for Your relays: by itself with a key in the app, by "Sign
 * in now" with a bunker or Amber, never for a read-only account. Note: the
 * allow-list is per relay, so the feed's or the lookup pool's sockets to a
 * group relay sign in too; it is the user's own list, so that is fine.
 * Apple twin: Services/Groups/GroupRelayKeys.swift.
 */
object GroupRelayKeys {
    private var account = ""
    private var keys: Set<String> = emptySet()

    /** The keys ([RelayStatusBook.key]) for [account]. Another account's keys never count. */
    @Synchronized fun current(account: String): Set<String> =
        if (account.isNotEmpty() && account == this.account) keys else emptySet()

    /** Replaces the set; true when it changed. */
    @Synchronized fun set(urls: Collection<String>, account: String): Boolean {
        val next = urls.map(RelayStatusBook::key).filter { it.isNotEmpty() }.toSet()
        if (next == keys && account == this.account) return false
        keys = next
        this.account = account
        return true
    }
}
