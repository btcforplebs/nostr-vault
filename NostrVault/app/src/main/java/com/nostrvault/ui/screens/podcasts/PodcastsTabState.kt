package com.nostrvault.ui.screens.podcasts

import com.nostrvault.data.podcast.PodcastEpisodeRef
import com.nostrvault.data.podcast.PodcastShowRef
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/** A page opened inside the tab, over the sections page. */
sealed class PodcastsPage {
    data class Show(val show: PodcastShowRef) : PodcastsPage()
    data class Episode(val episode: PodcastEpisodeRef) : PodcastsPage()
    /** "Add RSS link", opened from the + tile in Your shows. */
    data object AddFeed : PodcastsPage()
    /** Publishing (F4 P2-D): a new show, one of your shows, its editor and a new episode. The String is the show's hex pubkey. */
    data object NewShow : PodcastsPage()
    data class ManageShow(val show: String) : PodcastsPage()
    data class EditShow(val show: String) : PodcastsPage()
    data class NewEpisode(val show: String) : PodcastsPage()
}

/**
 * The Podcasts tab's search text and opened "Show all" shelves (kept while
 * the app runs, so Back from a show finds them as they were), and the pages
 * opened over the tab. Apple twin: PodcastsTabState.swift.
 */
object PodcastsTabState {
    private val _query = MutableStateFlow("")
    val query: StateFlow<String> = _query.asStateFlow()
    private val _expanded = MutableStateFlow<Set<String>>(emptySet())
    val expanded: StateFlow<Set<String>> = _expanded.asStateFlow()
    private val _path = MutableStateFlow<List<PodcastsPage>>(emptyList())
    val path: StateFlow<List<PodcastsPage>> = _path.asStateFlow()

    fun setQuery(query: String) { _query.value = query }

    /** Opens or closes a shelf's "Show all". */
    fun toggle(section: String) {
        _expanded.value = if (section in _expanded.value) _expanded.value - section else _expanded.value + section
    }

    fun open(page: PodcastsPage) { _path.value = _path.value + page }
    fun back() { _path.value = _path.value.dropLast(1) }

    /** Only [page] over the tab (none for null): the Post fan's Episode starts here, not over pages left open. */
    fun openOnly(page: PodcastsPage?) { _path.value = listOfNotNull(page) }

    /**
     * Set by [reveal] for a page opened from outside the Audio feed (a boost
     * note's Play row): the nav graph goes to the Feed tab, and the feed
     * switches to Audio › Podcasts, which clears it. Apple twin: BoostAudioReveal.
     */
    private val _revealRequested = MutableStateFlow(false)
    val revealRequested: StateFlow<Boolean> = _revealRequested.asStateFlow()

    /** Audio › Podcasts on [episode]'s show, then the episode, so Back lands on the show. */
    fun reveal(episode: com.nostrvault.data.podcast.PodcastEpisodeRef) {
        _path.value = listOf(PodcastsPage.Show(episode.show), PodcastsPage.Episode(episode))
        _revealRequested.value = true
    }

    fun consumeReveal() { _revealRequested.value = false }
}
