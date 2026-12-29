package com.nostrvault.ui.screens.relayriver

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.PhoneAndroid
import androidx.compose.material.icons.filled.TabletAndroid
import androidx.lifecycle.ViewModel
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.fips.FipsMeshManager
import com.nostrvault.fips.FipsStatus
import com.nostrvault.fips.MeshReach
import com.nostrvault.relay.HavenConfig
import com.nostrvault.relay.activeAddedAccount
import com.nostrvault.relay.desktopVaultWssURLs
import com.nostrvault.relay.desktopVaultsInEffect
import com.nostrvault.relay.relayListsFor
import com.nostrvault.service.FeedService
import com.nostrvault.service.NostrService
import com.nostrvault.service.groups.GroupService
import com.nostrvault.service.relayloading.engineOwnsFollowing
import com.nostrvault.ui.screens.devices.DevicesRules
import com.nostrvault.ui.screens.devices.icon
import com.nostrvault.ui.screens.groups.GroupsViewModel
import dagger.hilt.android.lifecycle.HiltViewModel
import javax.inject.Inject
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.conflate
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.merge
import kotlinx.coroutines.withContext

/**
 * Reads the river's real data from what the app already holds, and again
 * whenever that changes while the river is on screen. It only reads: no
 * setting is written and no relay is asked. iOS `RelayRiverModel`.
 */
@HiltViewModel
class RelayRiverViewModel @Inject constructor(
    private val configStore: ConfigStore,
    private val nostrService: NostrService,
    private val feedService: FeedService,
    private val groupService: GroupService,
    private val mesh: FipsMeshManager,
) : ViewModel() {
    /** Null until it is first on screen. */
    private val _map = MutableStateFlow<RiverMap?>(null)
    val map: StateFlow<RiverMap?> = _map.asStateFlow()

    internal val traffic = RiverTraffic()

    /** Reads and listens until cancelled: run it only while the river is on screen. */
    suspend fun watch(tablet: Boolean): Unit = coroutineScope {
        // This phone and its devices at once: right after a cold start the rest can take seconds.
        if (_map.value == null) _map.value = RiverMap(devices = devices(configStore.config.value, mesh.status.value, tablet))
        try {
            merge(
                configStore.config, configStore.activeAccountHexPubkey, nostrService.outboxRelays, nostrService.relayLists,
                feedService.followedPubkeys, feedService.relayStates, groupService.entries, groupService.states, mesh.status,
            ).map { }.conflate().collect {
                traffic.listen(feedService.feedClients, this)
                _map.value = read(tablet)
                // Many of these change in bursts (a feed load touches dozens of relays).
                delay(SETTLE_MS)
            }
        } finally {
            traffic.stop()
        }
    }

    /** Thousands of follows' lists: counted off the main thread. */
    private suspend fun read(tablet: Boolean): RiverMap = withContext(Dispatchers.Default) {
        val config = configStore.config.value
        val ends = RiverMap.ends(
            RiverMap.Lists(
                read = config.activeFeedRelays,
                write = config.activeBlastrRelays,
                messages = config.activeAddedAccount?.let { config.relayListsFor(it).dms.orEmpty() } ?: config.dmInboxRelays,
                planned = feedService.outboxPlan.keys.toList(),
                blocked = config.blockedRelays,
                own = config.desktopVaultWssURLs + config.ownHavenDMInboxURLs + config.macRelayWssURL,
                engineReadsFollows = feedService.engineOwnsFollowing(),
            ),
            feedService.followedPubkeys.value, nostrService.outboxRelays.value, nostrService.relayLists.value,
        )
        RiverMap(ends.sources, ends.outlets, groups(), devices(config, mesh.status.value, tablet), ends.known)
    }

    private fun groups(): List<RiverMap.Group> {
        val states = groupService.states.value
        return groupService.entries.value.map { entry ->
            val state = states[entry.ref]
            RiverMap.Group(entry.ref.canonicalId, GroupsViewModel.displayName(entry, state), entry.ref.host,
                state?.members?.map { it.pubkey }?.sorted())
        }.distinctBy { it.id }.sortedWith(compareBy({ it.name.lowercase() }, { it.id }))
    }

    private companion object {
        const val SETTLE_MS = 400L

        /** This phone, then the account's others as Vault Mesh lists them. */
        fun devices(config: HavenConfig, status: FipsStatus, tablet: Boolean): List<RiverMap.Device> {
            val here = RiverMap.Device("this", if (tablet) "This tablet" else "This phone",
                if (tablet) Icons.Filled.TabletAndroid else Icons.Filled.PhoneAndroid, "You're here", inReach = true)
            val now = System.currentTimeMillis() / 1000
            return listOf(here) + DevicesRules.entries(MeshReach.devices(config, status), config.desktopVaultsInEffect).map {
                val seen = DevicesRules.status(it.device, status.running, now)
                RiverMap.Device(it.key, it.name, it.kind.icon, seen.text, seen.on)
            }
        }
    }
}
