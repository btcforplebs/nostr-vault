package com.nostrvault.service.groups

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.BlockedPeople
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.MessageLine
import com.nostrvault.data.model.muteRulesFor
import com.nostrvault.data.model.groups.GroupImeta
import com.nostrvault.data.model.groups.GroupMessage
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupWebFold
import com.nostrvault.service.FeedService
import com.nostrvault.service.InAppBanner
import com.nostrvault.service.LocalNotificationService
import com.nostrvault.service.NostrService
import com.nostrvault.service.ownAccountHexes
import com.nostrvault.service.threadTrustSet
import com.nostrvault.ui.components.NostrMentions
import com.nostrvault.ui.screens.groups.GroupChatMedia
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
 * screen, your own messages, someone you blocked, a muted word, what was
 * already read, or a group muted here (GroupMute; Mentions only lets a
 * message that names you through). A message from outside your web
 * (GroupWebFold) rings with its fold label and no picture, never its words.
 * Apple twin: GroupMessageAlerts (Tal).
 */
@Singleton
class GroupMessageAlerts @Inject constructor(
    private val groups: GroupService,
    private val readState: GroupUnread,
    private val notifications: LocalNotificationService,
    private val configStore: ConfigStore,
    private val nostrService: NostrService,
    private val mute: GroupMute,
    private val feedService: FeedService,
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
        // Muted words drop a group alert as they do a DM's (Apple parity).
        if (configStore.config.value.muteRulesFor(npub).hidesText(message.content)) return
        val mentionsMe = mentions(groups.account, NostrMentions.mentionedPubkeys(message.content))
        if (!mute.allowsAlert(ref, mentionsMe)) return
        val sender = nostrService.profiles.value[message.senderPubkey]
        val name = GroupsViewModel.displayName(ref, groups.entries.value, groups.states.value)
        // Someone outside your web folds here as in the chat (GroupWebFold, Tron #3280):
        // the label instead of their words, and no picture of theirs is loaded.
        val fold = GroupWebFold.fold(
            message,
            trusted = feedService.threadTrustSet(),
            blocked = blocked.mapTo(HashSet()) { it.lowercase() },
            own = feedService.ownAccountHexes().mapTo(HashSet()) { it.lowercase() },
            revealed = emptySet(),
        )
        val who = sender?.bestName ?: (message.senderPubkey.take(8) + "…")
        notifications.announceGroup(
            InAppBanner(
                id = message.id,
                title = name,
                text = if (fold == GroupWebFold.Fold.SHOWN) pillText(who, message.content, nostrService.profiles.value, message.media) else foldedPillText(who, message),
                type = TYPE,
                author = encode(ref),
                npub = npub,
                pictureUrl = if (fold == GroupWebFold.Fold.SHOWN) sender?.pictureURL else null,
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

        /** Whether [mentioned] (a message's nostr:npub / nprofile pubkeys) names [account]. */
        fun mentions(account: String, mentioned: List<String>): Boolean =
            account.isNotEmpty() && mentioned.any { it.equals(account, ignoreCase = true) }

        /** The pill: who wrote, and what, on one line. */
        fun pillText(
            sender: String,
            content: String,
            profiles: Map<String, FeedProfile> = emptyMap(),
            media: List<GroupImeta> = emptyList(),
        ): String {
            val line = MessageLine.of(content, profiles, GroupChatMedia.typed(media))
            return "$sender: " + (LocalNotificationService.dmPreview(line) ?: "sent a message")
        }

        /** The pill for a folded message: who wrote, and the fold label ("Photo from outside your web"), never the words. */
        fun foldedPillText(sender: String, message: GroupMessage): String {
            val parts = GroupChatMedia.parts(message.content, message.media)
            return "$sender: " + GroupWebFold.label(GroupWebFold.Fold.OUTSIDE, parts.text.isNotEmpty(), parts.images.size, parts.videos.size)
        }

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
