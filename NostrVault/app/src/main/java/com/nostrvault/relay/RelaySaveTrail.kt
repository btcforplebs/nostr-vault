package com.nostrvault.relay

/**
 * What becomes of the Relays page after its own last Save (iOS `RelaySaveTrail`, #4021). Save takes its lists as
 * published at once ([RelayDraft.saved]), but they aren't until the signer signs them.
 */
object RelaySaveTrail {
    /** A second Save of a list whose last Save has no answer yet. */
    const val WAITING = "your last save is still waiting for your signer"

    /**
     * [state] once the signer refused the relay list [saved] took as published: it never went out, so the page
     * compares with [before], what really is published, again. Without this every later Save on the page was refused
     * as older than the copy it opened with. Left alone when the lists were looked up again, or saved again, since.
     */
    fun relayListRefused(state: RelayDraft.State, saved: RelayDraft.Published, before: RelayDraft.Published): RelayDraft.State {
        val p = state.published
        if (p.relayListAt != saved.relayListAt || p.read != saved.read || p.write != saved.write) return state
        return state.copy(published = p.copy(
            read = before.read, write = before.write, relayListAt = before.relayListAt,
            relayListKnown = before.relayListKnown, relayListNoneFound = before.relayListNoneFound,
        ))
    }

    /** [relayListRefused] for the DM inbox. */
    fun dmListRefused(state: RelayDraft.State, saved: RelayDraft.Published, before: RelayDraft.Published): RelayDraft.State {
        val p = state.published
        if (p.dmListAt != saved.dmListAt || p.dms != saved.dms) return state
        return state.copy(published = p.copy(
            dms = before.dms, dmListAt = before.dmListAt, dmListKnown = before.dmListKnown, dmListNoneFound = before.dmListNoneFound,
        ))
    }
}
