package com.nostrvault.service.music

import android.content.Context
import com.nostrvault.service.DMFile
import com.nostrvault.service.DMFileLoader
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/**
 * An encrypted audio file from a message ([DMFile] link) on the app-wide player.
 * Play fetches it, checks its size and hash and opens it as a locked photo is
 * ([DMFileLoader]). The opened sound is only ever in memory: it is held here
 * until the player takes it ([take]), and goes when the player lets it go. The
 * player knows it by a hash, so the link and its key reach neither the lock
 * screen nor another app. Call on the main thread.
 */
class LockedAudio internal constructor(
    private val scope: CoroutineScope,
    private val open: suspend (Context, String) -> ByteArray,
    private val currentId: () -> String?,
    private val play: (PlayerTrack) -> Unit,
    private val toggle: () -> Unit,
) {
    /** The one being fetched and opened, or the one that [failed]. */
    data class Opening(val id: String, val failed: Boolean = false)

    private val _opening = MutableStateFlow<Opening?>(null)
    val opening: StateFlow<Opening?> = _opening.asStateFlow()
    private var job: Job? = null
    private var held: Pair<String, ByteArray>? = null

    /** Plays [link], or pauses or resumes it; while it is being opened, stops that. */
    fun tap(context: Context, link: String) {
        val id = id(link)
        val wasOpening = _opening.value == Opening(id)
        job?.cancel()
        _opening.value = null
        if (currentId() == id) return toggle()
        if (wasOpening) return
        _opening.value = Opening(id)
        val before = currentId()
        job = scope.launch {
            val bytes = try {
                open(context, link).takeIf { it.isNotEmpty() }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                null
            } catch (_: OutOfMemoryError) {
                null
            }
            _opening.value = if (bytes == null) Opening(id, failed = true) else null
            // Something else was started or stopped meanwhile: that was the later wish.
            if (bytes == null || currentId() != before) return@launch
            synchronized(this@LockedAudio) { held = id to bytes }
            play(PlayerTrack(id = id, title = "Audio", artist = "Message", artworkUrl = null, audioUrl = id, durationSec = null))
        }
    }

    /** The opened sound for the player's item at [uri], once; null for any other item. */
    @Synchronized
    fun take(uri: String): ByteArray? {
        val sound = held?.takeIf { it.first == uri } ?: return null
        held = null
        return sound.second
    }

    companion object {
        private const val SCHEME = "nvdm-audio://"

        fun id(link: String): String = SCHEME + DMFile.sha256Hex(link.toByteArray())

        val app: LockedAudio by lazy {
            LockedAudio(
                scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate),
                // The videos' gate: a long recording doesn't hold up the photos.
                open = { context, link -> DMFileLoader.open(context, link, video = true).first },
                currentId = { MusicPlayer.current.value?.id },
                play = { MusicPlayer.playTracks(listOf(it)) },
                toggle = MusicPlayer::togglePlayPause,
            )
        }
    }
}
