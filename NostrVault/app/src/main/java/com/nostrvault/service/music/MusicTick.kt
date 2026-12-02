package com.nostrvault.service.music

/**
 * How often the mini player's position is read. On screen it moves the bar
 * twice a second. A live stream shows no position, so it has no tick. In the
 * background nobody sees the bar; the tick only keeps an episode's place, which
 * is written at most every 10 s anyway (AudioResumeStore). Perf review
 * 2026-12-02 #7.
 */
object MusicTick {
    const val ON_SCREEN_MS = 500L
    const val BACKGROUND_MS = 10_000L

    fun delayMs(isLive: Boolean, appInForeground: Boolean): Long? = when {
        isLive -> null
        appInForeground -> ON_SCREEN_MS
        else -> BACKGROUND_MS
    }
}
