package com.nostrvault.service.audio

import com.nostrvault.data.audio.ZapSplit
import java.util.concurrent.ConcurrentHashMap

/**
 * The zap splits of songs handed to the player, by address, so Now Playing (which only has the song's address) pays
 * the same people the row does, and so do boosts and streaming sats. Filled by [com.nostrvault.ui.screens.audio.toPlayerTrack].
 */
object SongZapSplits {
    private val byAddress = ConcurrentHashMap<String, List<ZapSplit>>()
    private val tagsByAddress = ConcurrentHashMap<String, List<List<String>>>()

    fun remember(track: NostrTrack) {
        if (track.zapSplits.isEmpty()) byAddress.remove(track.address) else byAddress[track.address] = track.zapSplits
        tagsByAddress[track.address] = track.zapTags
    }

    fun forAddress(address: String): List<ZapSplit> = byAddress[address].orEmpty()

    /** The song's `zap` tags as written; empty when it has none or was never seen. */
    fun tagsFor(address: String): List<List<String>> = tagsByAddress[address].orEmpty()
}
