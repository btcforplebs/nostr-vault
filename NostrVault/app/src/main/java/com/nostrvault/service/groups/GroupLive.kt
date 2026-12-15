package com.nostrvault.service.groups

import com.nostrvault.data.model.groups.GroupList10009
import com.nostrvault.data.model.groups.GroupRef
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Which joined groups have a live voice room: the relay-signed 39004 that
 * [GroupService] already holds per group ([GroupService.GroupState.live], from
 * the metadata REQ every joined group keeps open) lists at least one person.
 * No subscription of its own. The Messages tab's "Live" badge reads [any]; a
 * group row's "Live · N" pill reads [count] of its own state.
 * Apple twin: GroupLive (Tory); web twin: Tara.
 */
@Singleton
class GroupLive internal constructor(groups: GroupService, main: CoroutineDispatcher) {
    @Inject constructor(groups: GroupService) : this(groups, Dispatchers.Main.immediate)

    private val scope = CoroutineScope(SupervisorJob() + main)

    /** Joined groups whose room has someone in it now. */
    val live: StateFlow<Set<GroupRef>> = combine(groups.entries, groups.states) { entries, states -> liveRefs(entries, states) }
        .distinctUntilChanged()
        .stateIn(scope, SharingStarted.Eagerly, emptySet())

    /** Any joined group is live: the Messages tab shows "Live". */
    val any: StateFlow<Boolean> = live.map { it.isNotEmpty() }
        .distinctUntilChanged()
        .stateIn(scope, SharingStarted.Eagerly, false)

    companion object {
        /** How many people the relay lists in [state]'s room; 0 when empty or not known yet. */
        fun count(state: GroupService.GroupState?): Int = state?.live?.size ?: 0

        fun liveRefs(entries: List<GroupList10009.Entry>, states: Map<GroupRef, GroupService.GroupState>): Set<GroupRef> =
            entries.mapNotNullTo(LinkedHashSet()) { e -> e.ref.takeIf { count(states[it]) > 0 } }
    }
}
