package com.nostrvault.service.audio

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * Songs this device just published (kind 36787), so the Music tab shows them at once instead of waiting out its
 * 10-minute reuse or a relay that hasn't caught up (Music tab check 2026-12-07). Newest version per address wins.
 * iOS: NostrMusicSource after publish.
 */
object PublishedSongs {
    private val _songs = MutableStateFlow<List<NostrTrack>>(emptyList())
    val songs: StateFlow<List<NostrTrack>> = _songs.asStateFlow()

    /** Adds the signed song; a later version of the same address replaces the older one. */
    fun add(track: NostrTrack) {
        _songs.value = merged(_songs.value, listOf(track))
    }

    /** [into] plus [extra], one per address (the newest), newest first. */
    fun merged(into: List<NostrTrack>, extra: List<NostrTrack>): List<NostrTrack> =
        (into + extra).groupBy { it.address }.values
            .map { same -> same.maxBy { it.createdAt } }
            .sortedByDescending { it.createdAt }
}
