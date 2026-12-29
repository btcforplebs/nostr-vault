package com.nostrvault.ui.screens.podcasts.publish

import android.content.Context
import android.graphics.BitmapFactory
import android.net.Uri
import androidx.lifecycle.ViewModel
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.podcast.PodcastNostrShowLoader
import com.nostrvault.data.podcast.PodcastShowEdit
import com.nostrvault.data.podcast.ShowDraftStore
import com.nostrvault.data.podcast.ShowKeyBackup
import com.nostrvault.data.podcast.ShowKeyStore
import com.nostrvault.data.podcast.ShowSigner
import com.nostrvault.service.BlossomService
import com.nostrvault.service.NostrService
import com.nostrvault.service.audio.AudioPublishPlan
import com.nostrvault.service.audio.AudioPublishService
import com.nostrvault.service.podcast.PodcastPublisher
import com.nostrvault.service.podcast.ShowTheftWatch
import dagger.hilt.android.lifecycle.HiltViewModel
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.withContext
import java.io.File
import java.util.UUID
import javax.inject.Inject

/**
 * The publish screens' handle on the F4 services (P2-D): show keys, backup, publishing, uploads and the theft watch.
 * Also the active account's own shows ("Shows you publish"): the show keys this phone holds for it, plus the account
 * itself when it is an "as me" show. Apple twin: `OwnPodcastShows.swift` and the services the views call.
 */
@HiltViewModel
class PodcastPublishViewModel @Inject constructor(
    @ApplicationContext private val context: Context,
    val signer: ShowSigner,
    val backup: ShowKeyBackup,
    val publisher: PodcastPublisher,
    val loader: PodcastNostrShowLoader,
    val theft: ShowTheftWatch,
    private val blossom: BlossomService,
    private val nostrService: NostrService,
    val configStore: ConfigStore,
) : ViewModel() {
    val drafts = ShowDraftStore(context)
    val activeAccount: StateFlow<String> = configStore.activeAccountHexPubkey
    val owner: String get() = signer.activeOwner

    private val _ownShows = MutableStateFlow<List<String>>(emptyList())
    val ownShows: StateFlow<List<String>> = _ownShows.asStateFlow()
    private val checkedAsMe = HashSet<String>()

    /** A new upload for one publish screen; it keeps that screen's per-server rows. */
    fun newUpload(): AudioPublishService = AudioPublishService(blossom)

    /** The servers uploads go to: the owner's media servers, in their order. */
    val servers: List<String> get() = configStore.config.value.activeBlossomMirrors

    suspend fun refreshOwnShows() {
        val o = owner
        val found = if (o.isEmpty()) mutableListOf() else ShowKeyStore.shows(o).toMutableList()
        // An "as me" show is the account itself: no show key to find. One relay check per account a session.
        if (o.isNotEmpty() && !publisher.hasAsMe(o) && checkedAsMe.add(o)) runCatching { publisher.asMeSlot(o) }
        if (publisher.hasAsMe(o) && o !in found) found.add(0, o)
        _ownShows.value = found
        for (key in found) if (loader.show(key) == null) loader.load(key)
    }

    /**
     * The show an editor opens: as its relays have it now, with an unfinished edit on top. Null when that can't be
     * told, so an edit never starts from a guess or an old copy: too few of its relays answered, or a show that is out
     * wasn't found.
     */
    suspend fun openShow(show: String): PodcastShowEdit.Opened? {
        val o = owner
        val read = publisher.readShow(show) ?: return null
        val draft = drafts.draft(show, o)
        val from = drafts.from(show, o)
        if (read.event == null) {
            val isOut = from?.isOut == true || loader.show(show)?.title != null
            // Only a draft that says so, or every one of its relays, means it was never out.
            val neverOut = if (draft != null && from != null) read.mostAnswered else read.known
            if (isOut || read.ahead || !neverOut) return null
        } else if (!read.known) {
            return null
        }
        return PodcastShowEdit.open(read.event?.let(PodcastPublisher::discovered), draft?.let(PodcastShowEdit::fields), from)
    }

    /**
     * Every show key backup on this phone's and the Desktop Vaults' `/private`, saved here (Tron M1/M3 on #3141).
     * Returns a line for the page.
     */
    suspend fun restoreKeys(): String {
        val o = owner
        if (o.isEmpty()) return "No account is active."
        val restored = backup.restore(o)
        refreshOwnShows()
        if (restored.isEmpty()) return "No show keys were found in your Vaults."
        val ok = restored.count { it.verdict !is com.nostrvault.data.podcast.ShowKeyRules.RestoreVerdict.Refused }
        val notListed = restored.count { it.verdict == com.nostrvault.data.podcast.ShowKeyRules.RestoreVerdict.NotInList }
        val refused = restored.size - ok
        return buildString {
            append(if (ok == 1) "1 show key is on this phone." else "$ok show keys are on this phone.")
            if (notListed > 0) append(" $notListed aren't on your list of shows; edit the show and save to add it back.")
            if (refused > 0) append(" $refused couldn't be used and were left alone.")
        }
    }

    /**
     * A picked audio file copied into the app's cache (the picker's grant only lasts while the screen is up), with
     * its MIME type, or null when it can't be read or isn't audio we publish.
     */
    suspend fun copyAudio(uri: Uri): Pair<File, String>? = withContext(Dispatchers.IO) {
        val resolver = context.contentResolver
        val name = runCatching {
            resolver.query(uri, arrayOf(android.provider.OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) c.getString(0) else null
            }
        }.getOrNull() ?: uri.lastPathSegment.orEmpty()
        val mime = AudioPublishPlan.mime(resolver.getType(uri), name) ?: return@withContext null
        val ext = name.substringAfterLast('.', "audio")
        val dir = File(context.cacheDir, "audio-publish").apply { mkdirs() }
        val file = File(dir, "${UUID.randomUUID()}.$ext")
        val ok = runCatching { resolver.openInputStream(uri)?.use { input -> file.outputStream().use { input.copyTo(it) } } != null }
            .getOrDefault(false)
        if (ok && file.length() > 0) file to mime else { file.delete(); null }
    }

    /**
     * A picked cover sent as a JPEG (re-encoded, so camera location and other EXIF is dropped) through the post
     * upload path, signed by the active account. The hosted https link, or null.
     */
    suspend fun uploadCover(uri: Uri): String? = withContext(Dispatchers.IO) {
        val bitmap = runCatching {
            context.contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it) }
        }.getOrNull() ?: return@withContext null
        // The new JPEG drops the orientation tag, so the pixels are turned instead.
        val rotation = runCatching {
            context.contentResolver.openInputStream(uri)?.use { androidx.exifinterface.media.ExifInterface(it).rotationDegrees }
        }.getOrNull() ?: 0
        val scaled = com.nostrvault.service.media.uprightForJpeg(bitmap, rotation, 3000)
        val file = File(context.cacheDir, "audio-publish/cover-${UUID.randomUUID()}.jpg").apply { parentFile?.mkdirs() }
        try {
            file.outputStream().use { scaled.compress(android.graphics.Bitmap.CompressFormat.JPEG, 85, it) }
            val (sha, _) = AudioPublishService.hash(file) ?: return@withContext null
            val lock = nostrService.lockPostingAccount()
            when (val out = blossom.uploadForPost(file, sha, "image/jpeg", signAs = lock)) {
                is BlossomService.PostUploadOutcome.Hosted -> out.url.takeIf { it.startsWith("https://") }
                else -> null
            }
        } catch (e: Exception) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            null
        } finally {
            file.delete()
        }
    }
}
