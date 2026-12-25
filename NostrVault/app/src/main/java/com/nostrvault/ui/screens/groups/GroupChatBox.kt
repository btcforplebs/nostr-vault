package com.nostrvault.ui.screens.groups

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.listSaver
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.SnapshotStateMap
import androidx.lifecycle.ViewModel
import com.nostrvault.data.model.groups.GroupMessage
import com.nostrvault.ui.screens.dm.DMAttachmentTray

/**
 * What a group chat's composer holds besides its text: it stays while a profile or Group info is open on top of the
 * chat, and goes when the chat is left. A send that is still going outlives both. Main thread.
 */
internal class GroupChatBox : ViewModel() {
    /** Up to 10 photos, videos and Vault items per message (GroupMediaSender), uploaded when Send is tapped. */
    val tray = DMAttachmentTray<GroupMediaSender.Item>(GroupMediaSender::discard)
    /** The message the next one replies to (GroupReply): long-press Reply or a swipe left sets it. */
    var replyingTo by mutableStateOf<GroupMessage?>(null)
    var sending by mutableStateOf(false)
    var sendError by mutableStateOf<String?>(null)
    var uploadLine by mutableStateOf<String?>(null)

    /** The chat is the page on screen, not one under another page. */
    var onScreen = false
    /** The chat was left; the send in progress ends with the tray. */
    var left = false
        private set

    public override fun onCleared() {
        left = true
        if (!sending) tray.discardAll()
    }

    companion object {
        /** "@Name" picked into the box -> whose it is; saved with the text, so a name in it still means that person. */
        val MentionsSaver = listSaver<SnapshotStateMap<String, String>, String>(
            save = { map -> map.flatMap { listOf(it.key, it.value) } },
            restore = { flat -> mutableStateMapOf<String, String>().apply { flat.chunked(2).forEach { (name, key) -> put(name, key) } } },
        )
    }
}
