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
import com.nostrvault.service.groups.GroupRelays
import com.nostrvault.service.groups.GroupService
import com.nostrvault.service.groups.RelayFeedVisit
import com.nostrvault.service.relayloading.engineOwnsFollowing
import com.nostrvault.ui.screens.devices.DevicesRules
import com.nostrvault.ui.screens.devices.icon
import com.nostrvault.util.CleanMode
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
 * whenever that changes while the river is on screen. It asks no relay
 * anything and changes no relay list (that is [RiverRelaySave]); a card's
 * Relay feed is all it opens. iOS `RelayRiverModel`.
 */
@HiltViewModel
class RelayRiverViewModel @Inject constructor(
    private val configStore: ConfigStore,
    private val nostrService: NostrService,
    private val feedService: FeedService,
    private val groupService: GroupService,
    private val messagesRelays: GroupRelays,
    private val mesh: FipsMeshManager,
    private val visits: RelayFeedVisit,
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
                feedService.followedPubkeys, feedService.relayStates, messagesRelays.relays, groupService.states, mesh.status,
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

    /** Shows the relay [id] in the Relays feed, with the way back to the relays picked there. False when it can't be read. */
    fun openFeed(id: String, name: String): Boolean = visits.open(addressOf(id), name)

    /**
     * The relay [id] as it was written: the river's own spelling is all lower
     * case, and a path may not be. The account's lists first, then its follows'.
     */
    fun addressOf(id: String): String {
        val config = configStore.config.value
        val own = config.activeFeedRelays + config.activeBlastrRelays + config.dmInboxRelays
        val theirs = feedService.followedPubkeys.value.asSequence().flatMap { nostrService.outboxRelays.value[it].orEmpty() }
        return (own.asSequence() + theirs).firstOrNull { RiverMap.key(it) == id }?.trim() ?: id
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
        RiverMap(ends.sources, ends.outlets, groupRelays(), devices(config, mesh.status.value, tablet), ends.known)
    }

    /** The relays on top of Messages, in the same order and by the same names. */
    private fun groupRelays(): List<RiverMap.GroupRelay> {
        val states = groupService.states.value
        return messagesRelays.relays.value.map { relay ->
            RiverMap.GroupRelay.of(relay, { ref -> states[ref]?.members?.map { it.pubkey } }, CleanMode::shown)
        }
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
