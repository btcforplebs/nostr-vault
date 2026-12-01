package com.nostrvault.ui.screens.podcasts

import android.content.Context
import com.nostrvault.data.podcast.PodcastEpisodeRef
import com.nostrvault.data.podcast.PodcastShowRef
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/** The Podcasts tab's three parts. Apple twin: PodcastsSection. */
enum class PodcastsSection(val title: String, val shortTitle: String) {
    FOLLOWS("From your follows", "Follows"),
    SUBSCRIBED("Subscribed", "Subscribed"),
    ADD("Add RSS link", "Add link"),
}

/** A page opened inside the tab, over the section that opened it. */
sealed class PodcastsPage {
    data class Show(val show: PodcastShowRef) : PodcastsPage()
    data class Episode(val episode: PodcastEpisodeRef) : PodcastsPage()
}

/**
 * Which part of the Podcasts tab shows, and the pages opened over it. The
 * section is remembered across launches; pages are not. Apple twin: PodcastsTabState.swift.
 */
object PodcastsTabState {
    private const val PREFS = "podcasts"
    private const val KEY = "section"
    private var prefs: android.content.SharedPreferences? = null

    private val _section = MutableStateFlow(PodcastsSection.FOLLOWS)
    val section: StateFlow<PodcastsSection> = _section.asStateFlow()
    private val _path = MutableStateFlow<List<PodcastsPage>>(emptyList())
    val path: StateFlow<List<PodcastsPage>> = _path.asStateFlow()

    /** Reads the remembered section once; later calls do nothing. */
    fun init(context: Context) {
        if (prefs != null) return
        val p = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        prefs = p
        _section.value = p.getString(KEY, null)?.let { saved -> PodcastsSection.entries.find { it.name == saved } } ?: PodcastsSection.FOLLOWS
    }

    fun select(section: PodcastsSection) {
        _section.value = section
        prefs?.edit()?.putString(KEY, section.name)?.apply()
    }

    fun open(page: PodcastsPage) { _path.value = _path.value + page }
    fun back() { _path.value = _path.value.dropLast(1) }
}
