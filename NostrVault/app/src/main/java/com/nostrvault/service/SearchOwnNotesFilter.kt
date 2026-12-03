package com.nostrvault.service

import com.nostrvault.data.model.GlobalSearchResults

/**
 * The WoT page's search is for other people: notes written by any account
 * signed in on this device are left out of its Notes (they are in the
 * Vault's search). Profiles stay, so you can still find yourself in Users.
 */
object SearchOwnNotesFilter {

    /** [own]: every account on the device, lowercase hex ([ownSearchPubkeys]). */
    fun apply(results: GlobalSearchResults, own: Set<String>): GlobalSearchResults {
        if (own.isEmpty() || results.notes.isEmpty()) return results
        val notes = results.notes.filter { it.pubkey.lowercase() !in own }
        return if (notes.size == results.notes.size) results else results.copy(notes = notes)
    }
}
