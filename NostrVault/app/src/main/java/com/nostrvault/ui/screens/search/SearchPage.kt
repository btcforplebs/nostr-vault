package com.nostrvault.ui.screens

import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.GlobalSearchResults
import com.nostrvault.data.model.MuteRules
import com.nostrvault.data.model.PeopleSearchRank
import com.nostrvault.data.model.SearchFilter
import com.nostrvault.data.model.SearchResultsOrder
import com.nostrvault.service.SearchBlockFilter
import com.nostrvault.service.SearchInstantLocal
import com.nostrvault.service.SearchOwnNotesFilter

/** Everything the results list shows for one query, worked out off the main thread by [SearchPageBuilder]. */
internal data class SearchPage(
    val query: String = "",
    val filter: SearchFilter = SearchFilter.ALL,
    val inside: GlobalSearchResults = GlobalSearchResults(),
    /** People and notes from outside your web, folded under one line (D4; iOS outsideUsers / outsideNotes). */
    val outside: GlobalSearchResults = GlobalSearchResults(),
    val hashtags: List<String> = emptyList(),
    val links: List<SearchLink> = emptyList(),
    /** Notes of yours that match but belong to the Vault's search: "N in your Vault" when nothing else does. */
    val inYourVault: Int = 0,
    /** The search found something, before blocks and the filter: "No results" then offers Clear filter. */
    val foundAnything: Boolean = false,
    /** The only exact name is in the fold, so it opens by itself. */
    val opensOutside: Boolean = false,
) {
    val isEmpty: Boolean get() = inside.isEmpty && outside.isEmpty
}

/** What a page is built from: the two answers so far, and whose search it is. */
internal class SearchPageInputs(
    val query: String,
    val streamed: GlobalSearchResults,
    val instant: GlobalSearchResults,
    val circle: PeopleSearchRank.Circle,
    val filter: SearchFilter = SearchFilter.ALL,
    val activeHex: String = "",
    val blocked: Set<String> = emptySet(),
    val mutes: MuteRules? = null,
    val hidesOwnNotes: Boolean = false,
    val authorOf: (String) -> String? = { null },
    /** Which of these notes this device's own relay holds: what the Vault's search will find. */
    val onPhone: (List<FeedNote>) -> List<FeedNote> = { emptyList() },
)

/** Blocks, mutes, own notes, the who/when filter, then the order and the split. Pure. */
internal object SearchPageBuilder {
    fun build(from: SearchPageInputs): SearchPage {
        val merged = SearchInstantLocal.union(from.streamed, from.instant)
        val unblocked = SearchBlockFilter.apply(merged, from.blocked, from.authorOf)
        val unmuted = from.mutes?.let { SearchBlockFilter.applyMutes(unblocked, it, setOf(from.activeHex.lowercase())) } ?: unblocked
        val own = from.circle.own
        val others = if (from.hidesOwnNotes) SearchOwnNotesFilter.apply(unmuted, own) else unmuted
        val mine = if (from.hidesOwnNotes) unmuted.notes.filter { it.pubkey.lowercase() in own } else emptyList()
        val shown = from.filter.apply(others, from.activeHex, from.circle.follows)
        val split = SearchResultsOrder.apply(shown, from.query, from.circle)
        return SearchPage(
            query = from.query,
            filter = from.filter,
            inside = split.inside,
            outside = split.outside,
            // Read out of the matching notes, as on the iPhone; outside notes keep theirs in the fold.
            hashtags = SearchResultSections.hashtags(split.inside.notes, from.query),
            links = SearchResultSections.links(split.inside.notes),
            inYourVault = if (mine.isEmpty()) 0 else from.onPhone(mine).size,
            foundAnything = !merged.isEmpty,
            opensOutside = SearchResultsOrder.opensItself(split, from.query),
        )
    }
}
