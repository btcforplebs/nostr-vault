package com.nostrvault.ui.screens.profile

import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.selects.select
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Waits for a profile's outbox (their write relays from kind 10002).
 *
 * Returns the relays as soon as [listed] has them. Returns empty once
 * [lookup] has heard back from every relay it asked (plus [settleMs] for the
 * last event to be applied) with no list, or after [waitMs]. Before, a person
 * with no relay list always waited the full 6 s, and the empty retry waited
 * 6 s more (NV_PROFILE_LOAD_ANDROID 2026-12-07, fix 4).
 */
internal suspend fun awaitProfileOutbox(
    listed: Flow<List<String>>,
    lookup: suspend () -> Unit,
    current: () -> List<String>,
    waitMs: Long = ProfileFirstLoad.LIST_WAIT_MS,
    settleMs: Long = LIST_SETTLE_MS,
): List<String> = withTimeoutOrNull(waitMs) {
    coroutineScope {
        val found = async { listed.first() }
        val answered = async { lookup(); delay(settleMs); current() }
        val outbox = select { found.onAwait { it }; answered.onAwait { it } }
        found.cancel(); answered.cancel()
        outbox
    }
}.orEmpty()

/** How long after the last list relay's EOSE its event gets to land. */
internal const val LIST_SETTLE_MS = 300L
