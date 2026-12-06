package com.nostrvault.service.groups

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.BlockedPeople
import com.nostrvault.data.model.groups.GroupMessage
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.service.InAppBanner
import com.nostrvault.service.LocalNotificationService
import com.nostrvault.service.NostrService
import com.nostrvault.ui.screens.groups.GroupsViewModel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import javax.inject.Inject
import javax.inject.Singleton

/**
 * A group chat message gets the same notice as a DM (Logen 283d8461): a pill
 * while the app is open, a phone notification when it isn't, under the DM
 * switch and "Show message text". Titled with the group's name, never "DM";
 * a tap opens that group.
 *
 * Group messages never pass through this device's relay (GroupService opens
 * its own sockets), so they can't ride its NOTIFY markers the way DMs do:
 * this listens to [GroupService.arrivals] instead. Nothing for the chat on
 * screen, your own messages, someone you blocked, or what was already read.
 * Apple twin: GroupMessageAlerts (Tal).
 */
@Singleton
class GroupMessageAlerts @Inject constructor(
    private val groups: GroupService,
    private val readState: GroupUnread,
    private val notifications: LocalNotificationService,
    private val configStore: ConfigStore,
    private val nostrService: NostrService,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    init {
        scope.launch { groups.arrivals.collect { (ref, message) -> arrived(ref, message) } }
    }

    private fun arrived(ref: GroupRef, message: GroupMessage) {
        if (!shouldAlert(ref, message, readState.open.value, readState.marks.value[ref])) return
        val npub = nostrService.hexToNpub(groups.account) ?: return
        val blocked = configStore.config.value.blockedFor(npub).mapNotNull { nostrService.npubToHex(it) }.toSet()
        if (BlockedPeople.isBlocked(message.senderPubkey, blocked)) return
        val sender = nostrService.profiles.value[message.senderPubkey]
        val name = GroupsViewModel.displayName(ref, groups.entries.value, groups.states.value)
        notifications.announceGroup(
            InAppBanner(
                id = message.id,
                title = name,
                text = pillText(sender?.bestName ?: (message.senderPubkey.take(8) + "…"), message.content),
                type = TYPE,
                author = encode(ref),
                npub = npub,
                pictureUrl = sender?.pictureURL,
            ),
        )
    }

    companion object {
        /** The banner type for a group chat message: governed by the DM switch. */
        const val TYPE = "group"

        /**
         * Whether a live message rings: not while its chat is on screen, and
         * only past the group's read mark (none yet means its history hasn't
         * loaded, so nothing is known to be new).
         */
        fun shouldAlert(ref: GroupRef, message: GroupMessage, open: GroupRef?, mark: Long?): Boolean =
            !message.isFromMe && open != ref && mark != null && message.createdAt > mark

        /** The pill: who wrote, and what, on one line. */
        fun pillText(sender: String, content: String): String =
            "$sender: " + (LocalNotificationService.dmPreview(content) ?: "sent a message")

        /** The phone notification's text: the message only with "Show message text" on, as for a DM. */
        fun trayText(text: String, showsText: Boolean): String =
            if (showsText) text else LocalNotificationService.DM_TITLE_UNNAMED

        /** The group, carried as the banner's author so a tap can open it ([decode]). */
        fun encode(ref: GroupRef): String = ref.relayUrl + SEPARATOR + ref.groupId

        /** The group a banner names; the route parses it again with every refusal (GroupRoutes). */
        fun decode(author: String?): GroupRef? {
            val at = author?.lastIndexOf(SEPARATOR) ?: return null
            if (at <= 0 || at == author.length - 1) return null
            return GroupRef(author.substring(0, at), author.substring(at + 1))
        }

        private const val SEPARATOR = '|'
    }
}
