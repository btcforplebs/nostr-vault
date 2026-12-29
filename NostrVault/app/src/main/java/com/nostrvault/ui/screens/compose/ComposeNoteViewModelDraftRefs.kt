package com.nostrvault.ui.screens

import androidx.lifecycle.viewModelScope
import com.nostrvault.data.model.Draft
import com.nostrvault.data.model.FeedNote
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch

/**
 * What a draft knows about the notes it answers or quotes, for when those
 * notes aren't in memory: a draft resumed from Drafts after a restart, or one
 * written on another device. The composer then fetches them, and until they
 * land builds its tags from what the draft saved (Tidy, nv-research c6633663).
 */
internal object ComposeDraftRefs {
    /**
     * The note answered, as far as the draft knows it: its id, author and
     * thread root. Enough for [buildReplyTags] to send a reply, not a new note.
     * Kind 1: a parent that is really a NIP-22 comment target is only known
     * once it loads.
     */
    fun standInParent(replyToId: String, draft: Draft?): FeedNote {
        val root = draft?.rootId?.takeIf { it.isNotEmpty() && it != replyToId }
        return FeedNote.fromEvent(
            id = replyToId,
            pubkey = draft?.replyPubkey.orEmpty(),
            content = "",
            tags = if (root != null) listOf(listOf("e", root, "", "root")) else emptyList(),
            createdAt = 0,
            kind = 1,
            verify = { true },
        )
    }

    /** Reply tags without the author fields a stand-in parent couldn't fill. */
    fun withoutEmptyAuthors(tags: List<List<String>>): List<List<String>> = tags
        .filterNot { it.size >= 2 && it[0] == "p" && it[1].isEmpty() }
        .map { if (it.size == 5 && it[0] == "e" && it[4].isEmpty()) it.dropLast(1) else it }
}

/** The draft of what is in the box now, with every reference it can name. */
internal fun ComposeNoteViewModel.draftOf(content: String, pubkey: String = ""): Draft {
    val saved = resumedDraft
    val parent = replyToNoteId?.let { feedService.quoteTarget(it) }
    val cited = quoteCitedId()
    return Draft(
        id = draftId,
        content = content,
        pubkey = pubkey,
        replyToId = replyToNoteId,
        rootId = replyToNoteId?.let { parent?.threadRootId ?: saved?.rootId },
        replyPubkey = replyToNoteId?.let { parent?.pubkey?.takeIf(String::isNotEmpty) ?: saved?.replyPubkey },
        quoteId = cited,
        quotePubkey = cited?.let { quotedPubkey() },
        targetRelays = chosenRelays(),
    )
}

/** The quoted note's author: the loaded note's, else the one the draft saved. */
internal fun ComposeNoteViewModel.quotedPubkey(): String? =
    quoteTarget()?.pubkey?.takeIf(String::isNotEmpty) ?: resumedDraft?.quotePubkey?.takeIf(String::isNotEmpty)

/** Fetches [id] when it isn't in memory, and calls [loaded] once it is. */
internal fun ComposeNoteViewModel.whenLoaded(id: String, loaded: (FeedNote) -> Unit) {
    feedService.fetchMissingNote(id)
    viewModelScope.launch {
        feedService.parentNotesCache.first { feedService.quoteTarget(id) != null }
        feedService.quoteTarget(id)?.let(loaded)
    }
}

/**
 * Shows the quoted note, fetching it when it isn't loaded, and the original
 * when it is a bare repost (which carries only the original's id and author).
 */
internal fun ComposeNoteViewModel.loadQuoted(quoteToNoteId: String) {
    val quoted = quoteTarget()
    showQuoted(quoted)
    if (quoted == null) {
        whenLoaded(quoteToNoteId) { showQuoted(it); loadRepostOriginal(it) }
    } else {
        loadRepostOriginal(quoted)
    }
}

private fun ComposeNoteViewModel.loadRepostOriginal(quoted: FeedNote) {
    if (quoted.content.isNotEmpty()) return
    feedService.fetchMissingNote(quoted.id)
    viewModelScope.launch {
        feedService.parentNotesCache.first { cache ->
            cache[quoted.id]?.let { it.id == quoted.id && it.kind != 6 } == true
        }
        showQuoted(quoteTarget())
    }
}
