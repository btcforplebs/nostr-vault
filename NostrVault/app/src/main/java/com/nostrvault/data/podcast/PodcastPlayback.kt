package com.nostrvault.data.podcast

import com.nostrvault.service.audio.AudioSource
import com.nostrvault.service.music.MusicPlayer
import com.nostrvault.service.music.PlayerTrack

/**
 * Episodes go into the app's one player (B2's [MusicPlayer]) as Episode
 * items: back 15 / forward 30, speed and resume come from there.
 * Apple twin: PodcastPlayback.swift.
 */
object PodcastPlayback {
    fun track(episode: PodcastEpisodeRef) = PlayerTrack(
        id = episode.playerId,
        title = episode.title,
        artist = episode.showTitle,
        artworkUrl = episode.artworkUrl,
        audioUrl = episode.audioUrl,
        durationSec = episode.duration,
        pageUrl = episode.link,
        source = AudioSource.Episode(episode.playKey),
        podcast = PlayerPodcast.of(episode),
    )

    fun isCurrent(episode: PodcastEpisodeRef): Boolean = MusicPlayer.current.value?.id == episode.playerId

    /** Plays [episode], or pauses / resumes it when it is the one loaded. */
    fun toggle(episode: PodcastEpisodeRef) {
        if (isCurrent(episode)) MusicPlayer.togglePlayPause() else MusicPlayer.playTracks(listOf(track(episode)))
    }
}
