package com.nostrvault.util

import android.content.Context
import androidx.compose.runtime.mutableStateOf

/**
 * Settings → Privacy → Load link previews (iOS/web: the same switch). On (the default), a link card fetches the
 * linked page, or YouTube's thumbnail and oEmbed title, from this device. Off, no request at all: every link shows
 * the plain card with its domain.
 */
object LinkPreviewPrefs {
    private const val PREFS = "link_previews"
    private const val KEY = "load_link_previews"

    /** Compose state, so cards already on screen follow the switch. Null until first read. */
    private val state = mutableStateOf<Boolean?>(null)

    fun loads(context: Context): Boolean = state.value ?: context.applicationContext
        .getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(KEY, true).also { state.value = it }

    fun setLoads(context: Context, on: Boolean) {
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean(KEY, on).apply()
        state.value = on
    }
}
