package com.nostrvault.ui.screens.podcasts

import android.content.Context
import com.nostrvault.data.podcast.PodcastEpisodeRef
import com.nostrvault.data.podcast.PodcastShowRef
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/** A page opened inside the tab, over the sections page. */
sealed class PodcastsPage {
    data class Show(val show: PodcastShowRef) : PodcastsPage()
    data class Episode(val episode: PodcastEpisodeRef) : PodcastsPage()
    /** "Add RSS link", opened from the top-right menu or the + tile. */
    data object AddFeed : PodcastsPage()
}

/**
 * The Podcasts tab's Show and Sort choices (remembered across launches), the
 * search text and opened "Show all" sections (kept while the app runs, so Back
 * from a show finds them as they were), and the pages opened over the tab.
 * Apple twin: PodcastsTabState.swift.
 */
object PodcastsTabState {
    private const val PREFS = "podcasts"
    private const val KEY_SHOW = "show"
    private const val KEY_SORT = "sort"
    private var prefs: android.content.SharedPreferences? = null

    private val _show = MutableStateFlow(PodcastsShow.ALL)
    val show: StateFlow<PodcastsShow> = _show.asStateFlow()
    private val _sort = MutableStateFlow(PodcastsSort.MOST_SHARED)
    val sort: StateFlow<PodcastsSort> = _sort.asStateFlow()
    private val _query = MutableStateFlow("")
    val query: StateFlow<String> = _query.asStateFlow()
    private val _expanded = MutableStateFlow<Set<String>>(emptySet())
    val expanded: StateFlow<Set<String>> = _expanded.asStateFlow()
    private val _path = MutableStateFlow<List<PodcastsPage>>(emptyList())
    val path: StateFlow<List<PodcastsPage>> = _path.asStateFlow()

    /** Reads the remembered choices once; later calls do nothing. */
    fun init(context: Context) {
        if (prefs != null) return
        val p = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        prefs = p
        _show.value = p.getString(KEY_SHOW, null)?.let { saved -> PodcastsShow.entries.find { it.name == saved } } ?: PodcastsShow.ALL
        _sort.value = p.getString(KEY_SORT, null)?.let { saved -> PodcastsSort.entries.find { it.name == saved } } ?: PodcastsSort.MOST_SHARED
    }

    fun setShow(show: PodcastsShow) {
        _show.value = show
        prefs?.edit()?.putString(KEY_SHOW, show.name)?.apply()
    }

    fun setSort(sort: PodcastsSort) {
        _sort.value = sort
        prefs?.edit()?.putString(KEY_SORT, sort.name)?.apply()
    }

    fun setQuery(query: String) { _query.value = query }

    /** Opens or closes a section's "Show all". */
    fun toggle(section: String) {
        _expanded.value = if (section in _expanded.value) _expanded.value - section else _expanded.value + section
    }

    fun open(page: PodcastsPage) { _path.value = _path.value + page }
    fun back() { _path.value = _path.value.dropLast(1) }
}
