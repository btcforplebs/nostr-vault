package com.nostrvault.service

import java.util.concurrent.ConcurrentHashMap

/**
 * Profiles open on screen right now. Their kind 0 skips the 200 ms
 * emit debounce that batches profiles for lists: the header showed about
 * 200 ms after its kind 0 arrived (NV_PROFILE_LOAD_ANDROID 2026-12-07, fix 7).
 * Counted, so two screens on the same person both have to close.
 */
class OpenProfiles {
    private val open = ConcurrentHashMap<String, Int>()

    fun opened(pubkey: String) { open.merge(pubkey, 1, Int::plus) }

    fun closed(pubkey: String) { open.computeIfPresent(pubkey) { _, n -> (n - 1).takeIf { it > 0 } } }

    operator fun contains(pubkey: String): Boolean = open.containsKey(pubkey)

    /** One screen's mark: [set] moves it to another pubkey, [clear] drops it. */
    inner class Mark {
        private var pubkey: String? = null
        @Synchronized fun set(pk: String) { if (pk == pubkey) return; clear(); opened(pk); pubkey = pk }
        @Synchronized fun clear() { pubkey?.let(::closed); pubkey = null }
    }
}
