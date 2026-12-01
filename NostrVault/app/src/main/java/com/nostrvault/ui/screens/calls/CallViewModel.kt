package com.nostrvault.ui.screens.calls

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.service.NostrService
import com.nostrvault.service.calls.CallController
import com.nostrvault.service.calls.CallMedia
import com.nostrvault.service.calls.CallState
import com.nostrvault.service.calls.CallType
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import javax.inject.Inject

/** The call screens' view of [CallController]: state, media switches, and the taps. */
@HiltViewModel
class CallViewModel @Inject constructor(
    private val controller: CallController,
    private val nostrService: NostrService,
) : ViewModel() {
    val state: StateFlow<CallState> = controller.state
    val media: CallMedia get() = controller.media
    val profiles: StateFlow<Map<String, FeedProfile>> = nostrService.profiles

    fun ensureProfile(pubkey: String) {
        if (profiles.value[pubkey] == null) nostrService.fetchMissingProfiles(listOf(pubkey))
    }

    /** Starts a call; [onError] gets why it didn't. */
    fun call(peer: String, type: CallType, onError: (String) -> Unit) {
        CallOverlayState.minimised.value = false
        viewModelScope.launch { controller.call(peer, type)?.let(onError) }
    }

    fun accept() { CallOverlayState.minimised.value = false; viewModelScope.launch { controller.accept() } }
    fun reject() { viewModelScope.launch { controller.reject() } }
    fun hangup() { viewModelScope.launch { controller.hangup() } }
}

/** Call-screen state that outlives any one screen: minimised or not, and when the call connected. */
object CallOverlayState {
    val minimised = MutableStateFlow(false)
    private val _connectedAt = MutableStateFlow<Pair<String, Long>?>(null)
    val connectedAt: StateFlow<Pair<String, Long>?> = _connectedAt.asStateFlow()

    fun observe(state: CallState) {
        if (state is CallState.Connected && _connectedAt.value?.first != state.callId) {
            _connectedAt.value = state.callId to System.currentTimeMillis()
        }
        if (state == CallState.Idle) minimised.value = false
    }
}
