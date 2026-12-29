package com.nostrvault.ui.components

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.nostrvault.data.gif.NostrBuildGif
import com.nostrvault.data.gif.NostrBuildGifs
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/** The GIF picker's search: "Show more" adds to the words that were searched, and a new search replaces one still loading. */
internal class GifSearch(
    private val scope: CoroutineScope,
    private val fetch: suspend (String, Int) -> List<NostrBuildGif> = NostrBuildGifs::search,
) {
    var gifs by mutableStateOf<List<NostrBuildGif>>(emptyList())
        private set
    /** The words [gifs] are for. */
    var searched by mutableStateOf("")
        private set
    var loading by mutableStateOf(false)
        private set
    var error by mutableStateOf<String?>(null)
        private set
    var canShowMore by mutableStateOf(false)
        private set
    private var page = 0
    private var job: Job? = null

    fun search(words: String) {
        val term = words.trim()
        if (term.isNotEmpty()) load(term, 0)
    }

    fun showMore() {
        if (!loading && canShowMore) load(searched, page + 1)
    }

    private fun load(term: String, wanted: Int) {
        job?.cancel()
        loading = true
        error = null
        job = scope.launch {
            try {
                val found = fetch(term, wanted)
                gifs = if (wanted > 0) (gifs + found).distinctBy { it.id } else found
                page = wanted
                searched = term
                canShowMore = found.size >= NostrBuildGifs.PAGE_SIZE && wanted < LAST_PAGE
            } catch (e: CancellationException) {
                throw e // a newer search took over, and is the one loading now
            } catch (e: Exception) {
                error = e.message ?: "Couldn't reach nostr.build"
            }
            loading = false
        }
    }

    private companion object {
        const val LAST_PAGE = 4
    }
}
