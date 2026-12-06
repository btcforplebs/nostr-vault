package com.nostrvault.service.music

/**
 * Something that follows the app-wide player's clock (F4 streaming sats). [MusicPlayer] is an object, so a Hilt
 * singleton attaches itself through [MusicPlayer.observer]. Songs and episodes only: live, clips and web pages are
 * never reported. Apple: the direct `ValueStreamService.shared` calls in MusicPlayerService.swift.
 */
interface PlaybackObserver {
    /** Every tick while playing, and on every play/pause change. [elapsedSec] is the media position. */
    fun observe(track: PlayerTrack, elapsedSec: Double, rate: Double, playing: Boolean)

    /** [track] played to its end. */
    fun ended(track: PlayerTrack)

    /** The app went to the background. */
    fun leftForeground()

    companion object {
        /** Builds the real observer on its first call, so nothing is made at launch. */
        fun later(make: () -> PlaybackObserver): PlaybackObserver = object : PlaybackObserver {
            private val real = lazy(make)
            override fun observe(track: PlayerTrack, elapsedSec: Double, rate: Double, playing: Boolean) =
                real.value.observe(track, elapsedSec, rate, playing)
            override fun ended(track: PlayerTrack) = real.value.ended(track)
            // Nothing played yet: nothing to settle, and no reason to build it.
            override fun leftForeground() { if (real.isInitialized()) real.value.leftForeground() }
        }
    }
}
