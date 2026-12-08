package com.nostrvault.ui.screens.groups

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.service.FeedService
import com.nostrvault.service.ownAccountHexes
import com.nostrvault.service.threadTrustGateSet
import com.nostrvault.service.threadTrustSet
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import javax.inject.Inject

/**
 * What a group chat needs to fold messages from outside your web
 * ([com.nostrvault.data.model.groups.GroupWebFold]): the same sets the Live
 * chat fold reads (`LiveStreamViewModel.trusted` / `blocked`), re-read when
 * your web, follows or blocks change, so a follow or block applies at once.
 * Only while something on screen reads them: the folded bar's voice circle
 * makes this view model app-wide, so idle it stops listening.
 */
@HiltViewModel
class GroupWebFoldViewModel @Inject constructor(
    private val feedService: FeedService,
    configStore: ConfigStore,
) : ViewModel() {

    /** Your web without the people you blocked. Empty = not loaded yet: fails closed. */
    val trusted: StateFlow<Set<String>> = feedService.threadTrustGateSet
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), feedService.threadTrustSet())

    /** The open account's blocked people, folded with their own label. */
    val blocked: StateFlow<Set<String>> = configStore.config
        .map { feedService.blockedHexForActiveAccount().mapTo(HashSet()) { it.lowercase() } }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), feedService.blockedHexForActiveAccount().mapTo(HashSet()) { it.lowercase() })

    /** Every account on this device: their messages always show. */
    val own: StateFlow<Set<String>> = configStore.config
        .map { feedService.ownAccountHexes().mapTo(HashSet()) { it.lowercase() } }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), feedService.ownAccountHexes().mapTo(HashSet()) { it.lowercase() })
}
