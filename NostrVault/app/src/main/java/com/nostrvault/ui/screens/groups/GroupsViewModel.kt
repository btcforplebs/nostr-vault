package com.nostrvault.ui.screens.groups

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.groups.GroupList10009
import com.nostrvault.data.model.groups.GroupMessage
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.remote.WebSocketClient
import com.nostrvault.service.NostrService
import com.nostrvault.service.groups.GroupService
import dagger.hilt.android.lifecycle.HiltViewModel
import com.nostrvault.service.ownAccountHexes
import com.nostrvault.service.threadTrustGateSet
import com.nostrvault.service.threadTrustSet
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import javax.inject.Inject

/**
 * What the group screens show and do (groups rebuild D3): the rows, chats and
 * info of [GroupService], and member names from the profile cache. Apple twin:
 * Services/Groups/GroupService+Display.swift.
 */
@HiltViewModel
class GroupsViewModel @Inject constructor(
    val groups: GroupService,
    private val nostrService: NostrService,
    /** Where a group photo goes up (GroupPhotoUpload). */
    val blossomService: com.nostrvault.service.BlossomService,
    /** Your follows, for "people you follow are here" on a group preview. */
    private val feedService: com.nostrvault.service.FeedService,
    /** Each group's read mark and unread state, app-wide. */
    val readState: com.nostrvault.service.groups.GroupUnread,
    /** Each group's notification setting on this device (GroupMute). */
    val mute: com.nostrvault.service.groups.GroupMute,
    /** Your group relays and their chats, sorted (the relay row of Messages). */
    val relays: com.nostrvault.service.groups.GroupRelays,
    /** Your Vault's photos and videos, for the chat's + menu (ChatAttachMenu). */
    private val vaultMedia: com.nostrvault.ui.screens.BlossomPickerMedia,
) : ViewModel() {
    suspend fun loadVaultMedia(): List<com.nostrvault.ui.screens.BlossomMediaItem> = vaultMedia.load()

    val entries: StateFlow<List<GroupList10009.Entry>> = groups.entries
    val states: StateFlow<Map<GroupRef, GroupService.GroupState>> = groups.states
    val outgoing: StateFlow<Map<String, GroupService.Outgoing>> = groups.outgoing
    val relayStates: StateFlow<Map<String, WebSocketClient.ConnectionState>> = groups.relayStates
    val profiles: StateFlow<Map<String, FeedProfile>> = nostrService.profiles
    val follows: StateFlow<List<String>> = feedService.followedPubkeys
    val unread: StateFlow<Set<GroupRef>> = readState.unread
    val muted: StateFlow<Set<GroupRef>> = mute.muted
    val muteSettings: StateFlow<Map<GroupRef, com.nostrvault.service.groups.GroupMuteSetting>> = mute.settings
    val requests: StateFlow<List<com.nostrvault.service.groups.GroupRequests.Request>> = groups.requests.list

    /**
     * Who the join screen's member warning (GroupMemberWebCheck) trusts: the
     * open account's web as a thread judges it, blocked people taken out.
     */
    val memberTrust: StateFlow<Set<String>> = feedService.threadTrustGateSet
        .stateIn(viewModelScope, SharingStarted.Eagerly, feedService.threadTrustSet())

    /** Whether the open account's web is loaded enough for that warning to count (GroupMemberWebCheck.webReady). */
    val webReady: StateFlow<Boolean> = kotlinx.coroutines.flow.combine(
        feedService.followListIsKnown, feedService.followedPubkeys, feedService.wotPubkeys, feedService.wotWebFor,
        feedService.configStore.activeAccountHexPubkey,
    ) { known, follows, web, webFor, account ->
        com.nostrvault.data.model.groups.GroupMemberWebCheck.webReady(account, known, follows.size, web.size, webFor?.owner, webFor?.follows)
    }.stateIn(viewModelScope, SharingStarted.Eagerly, false)

    /** The open account's blocked people, hex, for the same warning. */
    val blocked: StateFlow<Set<String>> = feedService.configStore.config
        .map { feedService.blockedHexForActiveAccount() }
        .stateIn(viewModelScope, SharingStarted.Eagerly, feedService.blockedHexForActiveAccount())

    /**
     * This device's accounts and the open one, never counted by the warning.
     * Not `deviceAccountHexes()`: that adds `whitelistedNpubs`, which holds other
     * people (relay-follow accounts, old starter-pack npubs), and skipping them
     * would hide a blocked person on that list (Tron, #3268).
     */
    fun ownAccounts(): Set<String> = feedService.ownAccountHexes()

    /** The open account: a group's page closes when it changes. */
    val account: StateFlow<String> = feedService.configStore.activeAccountHexPubkey

    val canSign: Boolean get() = groups.sending.canSign
    /** Group info's who-invited-whom read (GroupMemberTreeSection). */
    val memberTree = GroupMemberTreeLoader(nostrService)
    val allowLoopback: Boolean get() = groups.allowLoopback

    fun start() = groups.start()
    fun markRead(ref: GroupRef) = readState.markRead(ref)
    fun fetchProfiles(pubkeys: List<String>) = nostrService.fetchMissingProfiles(pubkeys)

    /** What to call a member: "You", their profile name, or the start of their key. */
    fun memberName(pubkey: String, profiles: Map<String, FeedProfile>): String =
        if (pubkey == groups.account) "You" else profiles[pubkey]?.bestName ?: (pubkey.take(8) + "…")

    companion object {
        /** The 39000 name, else the name the 10009 gave it, else its id. */
        fun displayName(entry: GroupList10009.Entry, state: GroupService.GroupState?): String {
            val name = state?.info?.name
            if (name != null && name != entry.ref.groupId) return name
            return entry.name ?: entry.ref.groupId
        }

        fun displayName(ref: GroupRef, entries: List<GroupList10009.Entry>, states: Map<GroupRef, GroupService.GroupState>) =
            displayName(entries.firstOrNull { it.ref == ref } ?: GroupList10009.Entry(ref, null), states[ref])

        /**
         * Why the group can't be shown now: the relay refused its REQ (its reason),
         * or its relay can't be reached. Null when all is well.
         */
        fun problem(
            ref: GroupRef,
            states: Map<GroupRef, GroupService.GroupState>,
            relayStates: Map<String, WebSocketClient.ConnectionState>,
        ): String? {
            states[ref]?.problem?.let { return it }
            // Down after we had a socket: the client is redialling with backoff.
            if (relayStates[ref.relayUrl] == WebSocketClient.ConnectionState.DISCONNECTED) return "Can't reach ${ref.host}"
            return null
        }

        /** The group's messages and ours still on the way, oldest first. */
        fun chatItems(
            ref: GroupRef,
            states: Map<GroupRef, GroupService.GroupState>,
            outgoing: Map<String, GroupService.Outgoing>,
        ): List<GroupChatItem> {
            val sent = states[ref]?.messages.orEmpty().map { GroupChatItem.Message(it) }
            val mine = outgoing.values.filter { it.ref == ref && it.id !in sent.map { s -> s.id } }.map { GroupChatItem.Outgoing(it) }
            return (sent + mine).sortedWith(compareBy<GroupChatItem> { it.createdAt }.thenBy { it.id })
        }
    }
}

/** One bubble in a group chat. */
sealed class GroupChatItem {
    abstract val id: String
    abstract val createdAt: Long

    data class Message(val message: GroupMessage) : GroupChatItem() {
        override val id get() = message.id
        override val createdAt get() = message.createdAt
    }

    data class Outgoing(val item: GroupService.Outgoing) : GroupChatItem() {
        override val id get() = item.id
        override val createdAt get() = item.createdAt
    }
}
