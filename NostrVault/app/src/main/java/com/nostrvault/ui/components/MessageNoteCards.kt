package com.nostrvault.ui.components

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.widthIn
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.service.FeedService
import com.nostrvault.ui.navigation.BridgeEntityDecoder
import com.nostrvault.ui.navigation.DeepLinkRouter
import com.nostrvault.ui.navigation.DeepLinkTarget
import com.nostrvault.ui.navigation.PendingDeepLink
import com.nostrvault.ui.navigation.Screen
import dagger.hilt.EntryPoint
import dagger.hilt.InstallIn
import dagger.hilt.android.EntryPointAccessors
import dagger.hilt.components.SingletonComponent

/**
 * The notes a chat message (DM or group) links to by `note1` / `nevent1` that this device already
 * holds, as cards under the words; a tap opens the note. Nothing here asks the network: a private
 * message must not make the app fetch anything, so a note not held yet stays a "Note" link in the
 * text ([MessageMentions]), fetched only when it is tapped. iOS twin: MessageNoteCards.swift.
 */
@Composable
fun MessageNoteCards(text: String, profiles: Map<String, FeedProfile>, modifier: Modifier = Modifier) {
    val ids = remember(text) { MessageMentions.linkedNoteIds(text) }
    if (ids.isEmpty()) return
    val feedService = messageNoteServices().feedService()
    val held = ids.mapNotNull { feedService.findNote(it) }
    if (held.isEmpty()) return
    Column(verticalArrangement = Arrangement.spacedBy(6.dp), modifier = modifier.widthIn(max = 280.dp)) {
        for (note in held) {
            QuotedNoteCard(note = note, profile = profiles[note.pubkey], profiles = profiles, onClick = ::openMessageNote)
        }
    }
}

/** A tapped "Note" / "Group" link in a chat message: the nav host opens it, fetching the note only now. */
fun openMessageNoteLink(link: String) {
    DeepLinkRouter.fromUri(link, BridgeEntityDecoder)?.let(PendingDeepLink::post)
}

/** A tapped note card, by its hex id. */
private fun openMessageNote(hexId: String) {
    PendingDeepLink.post(DeepLinkTarget(Screen.NoteDetail.createRoute(hexId)))
}

@EntryPoint
@InstallIn(SingletonComponent::class)
interface MessageNoteEntryPoint {
    fun feedService(): FeedService
}

@Composable
private fun messageNoteServices(): MessageNoteEntryPoint {
    val context = LocalContext.current
    return remember(context) {
        EntryPointAccessors.fromApplication(context.applicationContext, MessageNoteEntryPoint::class.java)
    }
}
