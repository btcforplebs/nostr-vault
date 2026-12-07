package com.nostrvault.service.audio

import com.nostrvault.data.audio.ZapSplit
import java.util.concurrent.ConcurrentHashMap

/**
 * The zap splits of songs handed to the player, by address, so Now Playing (which only has the song's address) pays
 * the same people the row does. Filled by [com.nostrvault.ui.screens.audio.toPlayerTrack].
 */
object SongZapSplits {
    private val byAddress = ConcurrentHashMap<String, List<ZapSplit>>()

    fun remember(track: NostrTrack) {
        if (track.zapSplits.isEmpty()) byAddress.remove(track.address) else byAddress[track.address] = track.zapSplits
    }

    fun forAddress(address: String): List<ZapSplit> = byAddress[address].orEmpty()
}
