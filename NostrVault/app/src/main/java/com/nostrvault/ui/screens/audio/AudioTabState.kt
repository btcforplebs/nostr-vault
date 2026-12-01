package com.nostrvault.ui.screens.audio

import android.content.Context
import android.content.SharedPreferences
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/** The Audio feed's two tabs (Audio plan B1). iOS: AudioTab in AudioTabState.swift. */
enum class AudioTab(val title: String) {
    MUSIC("Music"),
    PODCASTS("Podcasts"),
}

/**
 * Which Audio tab is showing. Shared so the toolbar shows Music's controls only on the Music tab, and so opening an
 * artist or album from the player brings the Music tab forward. Remembered across launches. iOS: AudioTabState.
 */
object AudioTabState {
    private const val PREFS = "audio"
    private const val KEY = "tab"
    private var prefs: SharedPreferences? = null

    private val _tab = MutableStateFlow(AudioTab.MUSIC)
    val tab: StateFlow<AudioTab> = _tab.asStateFlow()

    fun init(context: Context) {
        val p = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        prefs = p
        _tab.value = p.getString(KEY, null)?.let { saved -> AudioTab.entries.find { it.name == saved } } ?: AudioTab.MUSIC
    }

    fun select(tab: AudioTab) {
        _tab.value = tab
        prefs?.edit()?.putString(KEY, tab.name)?.apply()
    }
}
