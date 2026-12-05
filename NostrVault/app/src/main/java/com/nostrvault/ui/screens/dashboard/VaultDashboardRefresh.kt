package com.nostrvault.ui.screens.dashboard

import com.nostrvault.relay.RelayForegroundService.RelayStatus

/** When the vault dashboard reads again (V-D9). */
internal object VaultDashboardRefresh {
    /**
     * The relay status refreshes the dashboard on a change to RUNNING, not on
     * the value it already had when the screen opened: the screen's own
     * refresh covers that, and both together counted everything twice.
     */
    fun onStatus(previous: RelayStatus?, now: RelayStatus): Boolean =
        previous != null && previous != RelayStatus.RUNNING && now == RelayStatus.RUNNING

    /** Who and which day a GM count was for. */
    data class GreetingKey(val owner: String, val todayStartSec: Long)

    /**
     * The last GM counts still hold when they were for [key] and the store is
     * unchanged since (VaultStoreRead.queryIfChanged): every note is not read
     * again on each refresh. A new day recounts "today".
     */
    fun <T> reuse(last: Pair<GreetingKey, T>?, key: GreetingKey, storeUnchanged: Boolean): T? =
        last?.takeIf { storeUnchanged && it.first == key }?.second
}
