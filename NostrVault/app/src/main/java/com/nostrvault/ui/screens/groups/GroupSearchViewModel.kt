package com.nostrvault.ui.screens.groups

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.muteRulesForActiveAccount
import com.nostrvault.service.FeedService
import com.nostrvault.service.NostrService
import com.nostrvault.service.groups.GroupService
import com.nostrvault.service.ownAccountHexes
import com.nostrvault.service.threadTrustGateSet
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.conflate
import kotlinx.coroutines.flow.flatMapLatest
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.flow.stateIn
import javax.inject.Inject

/**
 * Runs [GroupSearch] off the main thread over what GroupService already holds for the open account, again when
 * a message, a block, a mute or your web changes. It opens no socket and asks no relay for anything.
 */
@HiltViewModel
class GroupSearchViewModel @Inject constructor(
    private val groups: GroupService,
    private val nostrService: NostrService,
    private val feedService: FeedService,
    private val configStore: ConfigStore,
) : ViewModel() {
    /** What [query] found; while a newer one runs, the last answer. */
    internal data class Found(val query: String = "", val hits: List<GroupSearch.Hit> = emptyList())

    private val query = MutableStateFlow("")
    fun search(text: String) { query.value = text }

    /** Forgotten as soon as the inbox leaves the screen, so an old answer never shows after a block made elsewhere. */
    @OptIn(ExperimentalCoroutinesApi::class)
    internal val found: StateFlow<Found> = query
        .flatMapLatest { if (it.isEmpty()) flowOf(Found()) else answers(it) }
        .flowOn(Dispatchers.Default)
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(stopTimeoutMillis = 0, replayExpirationMillis = 0), Found())

    private fun answers(query: String): Flow<Found> = combine(
        groups.entries, groups.states, nostrService.profiles, feedService.threadTrustGateSet, configStore.config,
    ) { entries, states, profiles, trusted, config ->
        val blocked = feedService.blockedHexForActiveAccount().mapTo(HashSet()) { it.lowercase() }
        val own = feedService.ownAccountHexes().mapTo(HashSet()) { it.lowercase() }
        val mutes = config.muteRulesForActiveAccount()
        Found(query, GroupSearch.find(query, entries, states, profiles) { GroupSearch.isShown(it, trusted, blocked, own, mutes) })
    }.conflate()
}

/** The groups [query] finds (blank: none), kept up to date while the inbox shows. */
@Composable
internal fun groupsFound(query: String, viewModel: GroupSearchViewModel = hiltViewModel()): GroupSearchViewModel.Found {
    LaunchedEffect(query) { viewModel.search(query) }
    val found by viewModel.found.collectAsState()
    return if (query.isEmpty()) GroupSearchViewModel.Found() else found
}
