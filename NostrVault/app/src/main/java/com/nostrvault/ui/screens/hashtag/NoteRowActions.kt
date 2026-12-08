package com.nostrvault.ui.screens

import com.nostrvault.data.model.FeedNote
import com.nostrvault.ui.components.AvatarMenuActions

/**
 * What a [HashtagNote] row asks of the screen showing it: the hashtag feeds
 * and the Relays feed draw the same row from their own models.
 */
interface NoteRowActions {
    val avatarMenu: AvatarMenuActions
    val defaultZapSats: Int
    fun quotedNoteFor(identifier: String): FeedNote?
    fun isOwnNote(pubkey: String): Boolean
    fun likeNote(noteId: String)
    fun repostNote(noteId: String)
    fun zapNote(noteId: String, notePubkey: String, amount: Int = defaultZapSats, comment: String = "")
}
