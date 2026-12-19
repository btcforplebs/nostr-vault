package com.nostrvault.ui.screens.settings

import com.nostrvault.relay.HavenConfig
import com.nostrvault.relay.RelayDraft
import com.nostrvault.relay.RelayMatrix
import com.nostrvault.relay.updatingRelays

/**
 * What a Save in Settings › Relays writes to the config, for one account's own lists ([updatingRelays], #3939).
 * Pure, so the stamp rules are tested without a phone.
 */
object RelaySaveConfig {

    /**
     * [cfg] with [state]'s draft written to [accountNpub]'s lists at Save. Stamped only for what goes out (#3939
     * step 4): a list being published takes the created_at of the event that goes out (stampOwnRelayListPost), so a
     * refused publish leaves the stamp alone. An edit kept on this device only is stamped [now], so launch adopts a
     * published copy only when it is newer (D5).
     */
    fun saved(cfg: HavenConfig, accountNpub: String, state: RelayDraft.State, plan: RelayDraft.Plan, now: Long): HavenConfig =
        cfg.updatingRelays(accountNpub) { view ->
            RelayMatrix.applying(state.draft, view).let {
                val edited = state.draft.dms.map(RelayMatrix::key).toSet() != state.start.dms.map(RelayMatrix::key).toSet()
                if (edited && plan.dmRelays == null) it.copy(dmRelaysUpdatedAt = now) else it
            }.let {
                val edited = state.draft.read != state.start.read || state.draft.write != state.start.write
                if (edited && plan.relayListTags == null) it.copy(relayListUpdatedAt = now) else it
            }.let {
                // Only an edit Save held here goes over the published list at the next open; a publish ends it.
                it.copy(
                    relayListHeldAt = if (plan.relayListHeld) now else if (plan.relayListTags != null) null else it.relayListHeldAt,
                    dmRelaysHeldAt = if (plan.dmListHeld) now else if (plan.dmRelays != null) null else it.dmRelaysHeldAt,
                )
            }
        }

    /** A publish that failed keeps the edit on this device: [hold] marks [accountNpub]'s list held at [now], the stamp untouched. */
    fun held(cfg: HavenConfig, accountNpub: String, now: Long, hold: (HavenConfig, Long) -> HavenConfig): HavenConfig =
        cfg.updatingRelays(accountNpub) { hold(it, now) }
}
