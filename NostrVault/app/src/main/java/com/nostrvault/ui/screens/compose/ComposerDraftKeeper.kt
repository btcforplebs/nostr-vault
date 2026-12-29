package com.nostrvault.ui.screens

import androidx.lifecycle.SavedStateHandle
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/**
 * Keeps one article, recipe or poll composer's draft on disk while it is
 * edited: a short pause after each change saves it, leaving the screen saves
 * it, publishing or discarding removes it. The draft belongs to the account
 * that opened the composer, even if another one becomes active meanwhile.
 * With a [handle], the draft being edited is found again when Android closed
 * the app and restores the screen: the form's text comes back on its own, and
 * without its draft a try already sent would go out a second time.
 * Twin of iOS `ComposerDraftKeeper`. Call it on the main thread.
 */
class ComposerDraftKeeper(
    val kind: ComposerDraft.Kind,
    val account: String,
    private val store: ComposerDraftStore,
    private val scope: CoroutineScope,
    private val now: () -> Long = System::currentTimeMillis,
    private val handle: SavedStateHandle? = null,
) {
    /** The draft being edited, once it has been saved or picked from the list. */
    var draftId: String? = null
        private set(value) {
            field = value
            handle?.set(DRAFT_KEY, value)
        }
    private var lastSaved: ComposerDraft? = null
    private var lastCover: String? = null
    private var pending: Job? = null
    /** The form as the composer last reported it, which may still be waiting for its autosave. */
    private var latest: Pair<ComposerDraft, java.io.File?>? = null

    /** The last try at posting this draft, when no relay is known to have taken it. */
    var attempt: SendAttempt? = null
        private set

    /**
     * The draft as it was when picked from the list, so Discard can put it
     * back instead of deleting work saved in an earlier session. Its cover's
     * bytes are held here (as iOS does), since editing overwrites the saved
     * file; a copy on disk would outlive Save Draft or a killed app.
     */
    private var opened: Pair<ComposerDraft, ByteArray?>? = null

    /**
     * Set after publish or discard, so a late autosave or leaving the screen
     * cannot bring the draft back.
     */
    private var finished = false

    /** The form as it was when Post was tapped, while that is being sent. */
    private var sent: Pair<ComposerDraft, String?>? = null

    /** The restored form's draft was posted before the app was closed, so posting the form again would be a second one. */
    var alreadyPosted = false
        private set
    /** That form as it came back; it isn't saved as a new draft unless it changes. */
    private var postedForm: ComposerDraft? = null

    /** The restored draft's cover and its type; the form has only the text. */
    var restoredCover: Pair<java.io.File, String?>? = null
        private set

    private val _others = MutableStateFlow<List<ComposerDraft>>(emptyList())
    /** The other saved drafts of this kind, for the "saved drafts" row. */
    val others: StateFlow<List<ComposerDraft>> = _others.asStateFlow()

    init {
        handle?.get<String>(DRAFT_KEY)?.let(::restore)
        refreshOthers()
    }

    private fun restore(id: String) {
        val draft = store.draft(id, account)
        if (draft == null) {
            alreadyPosted = store.wasPosted(id, account)
            // A posted one's id stays in the saved state until the form gets a draft again: Android can close the app twice.
            if (!alreadyPosted) draftId = null
            return
        }
        val picked = handle?.get<Boolean>(PICKED_KEY) == true
        val cover = open(draft)
        if (!picked) opened = null
        handle?.set(PICKED_KEY, picked)
        restoredCover = cover?.let { it to draft.coverMime }
    }

    /** Saves after a short pause, so typing writes once per pause, not per key. */
    fun changed(draft: ComposerDraft, cover: java.io.File?) {
        pending?.cancel()
        if (finished || isPostedForm(draft)) return
        latest = draft to cover
        pending = scope.launch {
            delay(AUTOSAVE_DELAY_MS)
            saveNow(draft, cover)
        }
    }

    /** Writes the draft now if it differs from what is on disk. */
    fun saveNow(draft: ComposerDraft, cover: java.io.File?) {
        pending?.cancel()
        if (finished || isPostedForm(draft)) return
        if (!draft.hasContent && cover == null && draftId == null) return
        val id = draftId ?: ComposerDraftStore.newId()
        val stamped = draft.copy(id = id, hasCover = cover != null, attempt = attempt)
        val coverKey = coverKey(cover)
        lastSaved?.let { if (it.sameContent(stamped) && lastCover == coverKey) return }
        val saved = stamped.copy(updatedAt = now())
        store.save(saved, cover, account)
        draftId = id
        lastSaved = saved
        lastCover = coverKey
    }

    private fun isPostedForm(draft: ComposerDraft): Boolean {
        if (!alreadyPosted) return false
        val form = postedForm ?: draft.also { postedForm = it }
        return sameForm(form, draft)
    }

    private fun sameForm(a: ComposerDraft, b: ComposerDraft): Boolean =
        a.copy(hasCover = false, attempt = null).sameContent(b.copy(hasCover = false, attempt = null))

    private fun coverKey(cover: java.io.File?): String? = cover?.let { "${it.path}:${it.lastModified()}:${it.length()}" }

    /**
     * Post was tapped: the draft is saved now, with [attempt] once there is one to send. Until [taken] or [notSending]
     * the other drafts can't be opened, so what is being sent stays the draft it came from.
     */
    fun sending(attempt: SendAttempt? = this.attempt) {
        this.attempt = attempt
        if (sent == null) sent = latest?.let { (draft, cover) -> draft to coverKey(cover) }
        _others.value = emptyList()
        latest?.let { (draft, cover) -> saveNow(draft, cover) }
    }

    /**
     * A relay took what was sent. The draft goes, unless the form was changed meanwhile: then it stays, with what was
     * typed, and this is false.
     */
    fun taken(): Boolean {
        val form = latest
        val was = sent
        if (form != null && was != null && !(sameForm(form.first, was.first) && coverKey(form.second) == was.second)) {
            saveNow(form.first, form.second)
            return false
        }
        draftId?.let { store.markPosted(it, account) }
        finish()
        return true
    }

    fun notSending() {
        sent = null
        refreshOthers()
    }

    /** Switches the composer to a saved draft. Returns its cover file. */
    fun open(draft: ComposerDraft): java.io.File? {
        pending?.cancel()
        val cover = store.cover(draft, account)
        val coverBytes = cover?.let { runCatching { it.readBytes() }.getOrNull() }
        draftId = draft.id
        attempt = draft.attempt
        latest = draft to cover
        lastSaved = draft
        lastCover = coverKey(cover)
        opened = draft to coverBytes
        handle?.set(PICKED_KEY, true)
        alreadyPosted = false
        refreshOthers()
        return cover
    }

    /** True when the composer is editing a draft that was saved before. */
    val editsSavedDraft: Boolean get() = opened != null

    fun delete(draft: ComposerDraft) {
        store.delete(draft.id, account)
        refreshOthers()
    }

    /** The post went out: drop the draft. */
    fun finish() {
        pending?.cancel()
        finished = true
        draftId?.let { store.delete(it, account) }
    }

    /**
     * The user chose Discard: a new draft goes away, and one picked from the
     * list goes back to how it was when it was opened.
     */
    fun discard() {
        val (draft, coverBytes) = opened ?: return finish()
        pending?.cancel()
        finished = true
        // Written back to the draft's own cover file, which save() keeps in place.
        val cover = coverBytes?.let { bytes ->
            runCatching { store.coverFile(draft.id, account).apply { parentFile?.mkdirs(); writeBytes(bytes) } }.getOrNull()
        }
        store.save(draft.copy(attempt = attempt), cover, account)
    }

    fun refreshOthers() {
        _others.value = store.drafts(kind, account).filter { it.id != draftId }
    }

    companion object {
        const val AUTOSAVE_DELAY_MS = 800L
        private const val DRAFT_KEY = "composerDraftId"
        private const val PICKED_KEY = "composerDraftPicked"
    }
}
