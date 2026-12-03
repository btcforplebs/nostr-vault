package com.nostrvault.ui.screens.groups

import androidx.lifecycle.ViewModel
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.service.NostrService
import com.nostrvault.service.groups.GroupService
import com.nostrvault.service.groups.GroupVoiceService
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.flow.StateFlow
import javax.inject.Inject

/**
 * What the voice room bar and screen show and do (group audio G4): the room
 * a group's relay announces, who it says is live, and this device's room
 * ([GroupVoiceService]). Apple twin: the voice part of GroupChatView /
 * GroupVoiceRoomView (G3).
 */
@HiltViewModel
class GroupVoiceViewModel @Inject constructor(
    val voice: GroupVoiceService,
    private val groups: GroupService,
    private val nostrService: NostrService,
) : ViewModel() {
    val state: StateFlow<GroupVoiceService.State> = voice.state
    val groupStates: StateFlow<Map<GroupRef, GroupService.GroupState>> = groups.states
    val profiles: StateFlow<Map<String, FeedProfile>> = nostrService.profiles

    fun join(ref: GroupRef) = voice.join(ref)
    fun leave() = voice.leave()
    fun setMuted(muted: Boolean) = voice.setMuted(muted)
    fun dismissFailure() = voice.dismissFailure()
    fun fetchProfiles(pubkeys: List<String>) { if (pubkeys.isNotEmpty()) nostrService.fetchMissingProfiles(pubkeys) }

    /** "You", their profile name, or the start of their key; a non-Nostr identity as LiveKit gave it. */
    fun name(person: GroupVoiceService.Person, profiles: Map<String, FeedProfile>): String = when {
        person.isMe -> "You"
        person.pubkey != null -> profiles[person.pubkey]?.bestName ?: (person.pubkey.take(8) + "…")
        else -> person.identity.take(16)
    }

    companion object {
        /** "No one in the room", "1 in the room", "3 in the room". */
        fun countLine(count: Int): String = if (count == 0) "No one in the room yet" else "$count in the room"
    }
}
