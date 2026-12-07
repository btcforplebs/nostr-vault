package com.nostrvault.service

import com.nostrvault.data.remote.LookupSocketPool

/**
 * The first [n] relays, counting a relay once however its URL is written
 * ("wss://relay.damus.io" and "wss://relay.damus.io/" are one). `take(3)`
 * before this asked hzrd149's damus twice and never asked pyramid, one of
 * his write relays (NV_PROFILE_LOAD_ANDROID 2026-12-07, fix 8).
 */
fun List<String>.firstDistinctRelays(n: Int = 3): List<String> =
    distinctBy { LookupSocketPool.relayKey(it) }.take(n)
