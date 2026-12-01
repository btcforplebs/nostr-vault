package com.nostrvault.service.audio

import android.content.Context
import android.content.SharedPreferences
import kotlinx.serialization.json.Json

/**
 * Remembers where each episode was left (Audio plan B2), in the app's preferences. Held in memory every tick,
 * written at most every 10 s and on pause or stop. Main thread only. iOS: AudioResumeStore.
 */
object AudioResumeStore {
    private const val PREFS = "audio_resume"
    private const val KEY = "positions"
    private const val WRITE_EVERY_MS = 10_000L
    private val json = Json { ignoreUnknownKeys = true }

    private var prefs: SharedPreferences? = null
    private var positions = AudioResumePositions()
    private var dirty = false
    private var lastWrite = 0L

    fun init(context: Context) {
        val p = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        prefs = p
        positions = p.getString(KEY, null)?.let { runCatching { json.decodeFromString<AudioResumePositions>(it) }.getOrNull() }
            ?: AudioResumePositions()
    }

    /** Where an item starts: its own start first, then the saved place, in ms. */
    fun startMs(id: String, source: AudioSource?, resumeAtMs: Long?): Long? {
        resumeAtMs?.takeIf { it > 500 }?.let { return it }
        if (source?.remembersPosition != true) return null
        return positions.position(id)?.let { (it * 1000).toLong() }
    }

    fun note(id: String, source: AudioSource?, positionMs: Long, durationMs: Long, flush: Boolean = false) {
        if (source?.remembersPosition != true) return
        val next = positions.record(id, positionMs / 1000.0, durationMs.takeIf { it > 0 }?.div(1000.0))
        if (next != positions) { positions = next; dirty = true }
        val now = System.currentTimeMillis()
        if (flush || now - lastWrite >= WRITE_EVERY_MS) write(now)
    }

    fun finish(id: String, source: AudioSource?) {
        if (source?.remembersPosition != true) return
        val next = positions.finish(id)
        if (next == positions) return
        positions = next
        dirty = true
        write(System.currentTimeMillis())
    }

    private fun write(now: Long) {
        lastWrite = now
        if (!dirty) return
        prefs?.edit()?.putString(KEY, json.encodeToString(AudioResumePositions.serializer(), positions))?.apply()
        dirty = false
    }
}
