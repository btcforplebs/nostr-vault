package com.nostrvault.ui.screens

import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch

// Where picked photos go in the text: the cursor spot each was picked at,
// kept in step with edits, and the link put there once its upload lands.
// The rules themselves are in ComposeNoteDraft.

/**
 * [text] with every relink of this Post applied. Post falls back to the text it
 * saved before waiting when the editor is blank, and that copy still holds the
 * other account's links (Tron, #1517: a note that was only the placed link).
 */
internal fun ComposeNoteViewModel.textAfterRelinks(text: String): String =
    relinks.fold(text) { acc, (old, new) -> ComposeNoteDraft.relink(acc, old, new) }.trim()

/** Every edit, typed or inserted, moves the photo spots along; a landed upload places its link. */
internal fun ComposeNoteViewModel.followEditsWithPlacements() {
    viewModelScope.launch { _content.collect { rebaseAnchors() } }
    // A photo uploaded again at Post under the posting account came back with
    // another link: the old account's link must not go out in the text.
    // Kept too for the text Post saved before it waited (see [textAfterRelinks]).
    uploads.onRelink = { old, new ->
        _content.value = ComposeNoteDraft.relink(_content.value, old, new)
        relinks += old to new
    }
    uploads.onDone = { attachment, done ->
        viewModelScope.launch(Dispatchers.Main) { placeLink(attachment.id, done.media.url) }
    }
}

    /** Adds [added] and starts their uploads; with the cursor inside the text they are placed there. */
    internal fun ComposeNoteViewModel.attach(added: List<Attachment>, caret: Int? = null) {
        // Post is waiting on the uploads it took: a photo added now would upload but never post.
        if (isPublishing.value) {
            added.forEach { com.nostrvault.data.gif.GifCache.deleteIfOwned(it.uri, context.cacheDir) }
            return
        }
        rebaseAnchors()
        // Relay media has its link already and was never placed: it goes at the end.
        ComposeNoteDraft.anchorFor(_content.value, caret)?.let { at ->
            _anchors.value = _anchors.value + added.filter { it.hostedUrl == null }.associate { it.id to at }
        }
        _attachments.value = _attachments.value + added
        sortToPostOrder()
        added.forEach { uploads.start(it) }
    }

    /** The note as the model holds it now. */
    private fun ComposeNoteViewModel.draftNow() =
        ComposeNoteDraft(_content.value, _attachments.value, uploads.states.value, _anchors.value)

    /** The strip follows the text: an edit that moved links moves their tiles. */
    private fun ComposeNoteViewModel.sortToPostOrder() {
        val sorted = draftNow().inPostOrder()
        if (sorted.map { it.id } != _attachments.value.map { it.id }) _attachments.value = sorted
    }

    /**
     * Moves the tile at [from] to [to]; the note posts in the new order
     * (ComposeNoteDraft.move). Not while Post waits on the uploads: what was
     * tapped is what posts.
     */
    internal fun ComposeNoteViewModel.moveAttachment(from: Int, to: Int) {
        if (isPublishing.value) return
        rebaseAnchors()
        val moved = draftNow().move(from, to)
        _anchors.value = moved.anchors
        anchorText = moved.text
        _attachments.value = moved.attachments
        if (moved.text != _content.value) _content.value = moved.text
        scheduleDraftSave()
    }

    /** Moves the photo spots to the current text (one edit since the last call). */
    internal fun ComposeNoteViewModel.rebaseAnchors() {
        val now = _content.value
        if (now == anchorText) return
        if (_anchors.value.isNotEmpty()) {
            _anchors.value = _anchors.value.mapValues { (_, at) -> ComposeNoteDraft.shift(anchorText, now, at) }
        }
        anchorText = now
        sortToPostOrder()
    }

    /** A placed photo's upload landed: its link goes in where it was picked. */
    internal fun ComposeNoteViewModel.placeLink(id: String, url: String?) {
        rebaseAnchors()
        if (_anchors.value[id] == null) return
        // Saved on this device only: its link comes at Post, and goes in here then.
        if (url == null) return
        if (_attachments.value.none { it.id == id }) {
            _anchors.value = _anchors.value - id
            return
        }
        // Photos picked together at one spot go in in strip order, not each in front of the last.
        val (text, anchors) = draftNow().place(id, url) ?: return
        _anchors.value = anchors
        anchorText = text
        _content.value = text
        scheduleDraftSave()
    }

