package com.nostrvault.ui.screens.settings.listbackup

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.service.FeedService
import com.nostrvault.service.FollowListScan
import com.nostrvault.service.FollowingBackupService
import com.nostrvault.service.ListBackupService
import com.nostrvault.service.ListHistory
import com.nostrvault.service.ListVersion
import com.nostrvault.service.ListVersionMerge
import com.nostrvault.service.ListWipeAlarmRule
import com.nostrvault.service.followScanRelays
import com.nostrvault.service.scanFollowLists
import com.nostrvault.ui.notification.NotificationManager
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import javax.inject.Inject

/** List backups and the wipe banner (iOS reads ListBackupService.shared directly). */
@HiltViewModel
class ListBackupViewModel @Inject constructor(
    private val service: ListBackupService,
    private val feedService: FeedService,
    private val notifications: NotificationManager,
    followingBackupService: FollowingBackupService,
    configStore: ConfigStore,
) : ViewModel() {
    val state: StateFlow<ListBackupService.State> = service.state
    val groups: StateFlow<Map<ListHistory.Key, List<ListVersion>>> = service.groups

    /** Wipe alarms not yet dismissed, newest first ([com.nostrvault.service.ListWipeAlarmRule]). */
    val wipes: StateFlow<List<Pair<ListHistory.Key, ListWipeAlarmRule.Alarm>>> =
        combine(service.groups, service.dismissed, service.importedIds) { g, d, i -> service.wipes(g, d, i) }
            .stateIn(viewModelScope, SharingStarted.Eagerly, emptyList())

    /** Changes with the active account, so pages reload for it. */
    val account: StateFlow<String> = configStore.activeAccountHexPubkey

    /** The follow lists saved on this phone for the active account, newest first; again each time one is saved or deleted. */
    val copies: StateFlow<List<ListVersion>> =
        combine(account, followingBackupService.snapshots) { pubkey, _ -> service.followCopies(pubkey) }
            .flowOn(Dispatchers.IO)
            .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), emptyList())

    fun deleteCopy(copy: ListVersion) { viewModelScope.launch(Dispatchers.IO) { service.deleteFollowCopy(copy) } }

    private val _scan = MutableStateFlow(FollowListScan())
    val scan: StateFlow<FollowListScan> = _scan.asStateFlow()
    private var scanJob: Job? = null

    init {
        // What a scan found is one account's.
        viewModelScope.launch {
            account.collect { pubkey ->
                if (_scan.value.pubkey == pubkey) return@collect
                scanJob?.cancel()
                _scan.value = FollowListScan()
            }
        }
    }

    fun scanRelays() {
        val pubkey = account.value
        if (_scan.value.running || pubkey.isEmpty()) return
        val relays = feedService.followScanRelays()
        _scan.value = FollowListScan(pubkey, running = true, asked = relays.size)
        scanJob = viewModelScope.launch { _scan.value = feedService.scanFollowLists(pubkey, relays) }
    }

    /** Live, so a Re-follow turns into a checkmark, and back if it couldn't be saved. */
    val followed: StateFlow<List<String>> = feedService.followedPubkeys

    /** Follows one person of [old] again through the ordinary Follow; what to tell them when it can't. */
    fun refollow(old: ListVersion, pubkey: String): String? {
        if (account.value != old.pubkey) return ListBackupService.OTHER_ACCOUNT
        feedService.followUser(pubkey)
        return null
    }

    fun load() { viewModelScope.launch { service.load() } }

    fun dismiss(alarm: ListWipeAlarmRule.Alarm) = service.dismiss(alarm)

    /** The list row's wipe mark: the vault's own versions only. */
    fun wiped(versions: List<ListVersion>) = service.wiped(versions)

    suspend fun preview(old: ListVersion) = service.previewNow(old, _scan.value.found)

    /** Runs to its end even if the page goes away (an account switch closes it); then what went wrong is said in a pill. */
    suspend fun restore(old: ListVersion, shown: ListBackupService.Preview): String? {
        val page = currentCoroutineContext()
        return withContext(NonCancellable) {
            service.restore(old, shown).also { if (it != null && !page.isActive) notifications.showError(it) }
        }
    }

    val profiles get() = service.profiles

    fun fetchProfiles(pubkeys: List<String>) = service.fetchProfiles(pubkeys)

    suspend fun mergeStart(key: ListHistory.Key) = service.mergeStart(key)

    fun opener(pubkey: String) = service.opener(pubkey)

    suspend fun saveMerge(key: ListHistory.Key, current: ListVersionMerge.Opened?, authors: Set<String>, rows: List<ListVersionMerge.Row>) =
        service.saveMerge(key, current, authors, rows)
}
