package com.nostrvault.ui.screens

import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.FeedProfile

/** The results list's sections, in the order they show. */
internal enum class SearchSection(val title: String, val more: String) {
    USERS("Users", "More users"),
    NOTES("Notes", "More notes"),
    /** Found by their bio, not their name. */
    BIO("Users", "More users"),
    OUTSIDE("", "More from outside your web"),
    HASHTAGS("Hashtags", "More hashtags"),
    LINKS("Links", "More links"),
}

/** One row of the results list. */
internal sealed interface SearchRow {
    val key: String
    val section: SearchSection

    data class Header(override val section: SearchSection, val title: String, override val key: String) : SearchRow

    /** "Show 12 from outside your web". */
    data object Fold : SearchRow {
        override val key = "outside-fold"
        override val section = SearchSection.OUTSIDE
    }

    data class Person(override val section: SearchSection, val profile: FeedProfile) : SearchRow {
        override val key get() = "p-${profile.pubkey}"
    }

    data class Note(override val section: SearchSection, val note: FeedNote) : SearchRow {
        override val key get() = "n-${note.id}"
    }

    data class Tag(val tag: String) : SearchRow {
        override val key get() = "tag-$tag"
        override val section get() = SearchSection.HASHTAGS
    }

    data class Link(val link: SearchLink) : SearchRow {
        override val key get() = "link-${link.url}"
        override val section get() = SearchSection.LINKS
    }
}

/**
 * Lays a [SearchPage] out as rows. Results stream in for seconds, and a row
 * that moves under your finger opens the wrong thing, so the rows down to the
 * last one on screen stay where they are; whatever is new goes below it, in
 * rank order. A section that has scrolled past goes on under a "More" header.
 */
internal object SearchRowPlan {

    /** How many people and notes the fold's line counts under [tab]. */
    fun outsideCount(page: SearchPage, tab: SearchResultFilter): Int =
        (if (SearchResultSections.shows(tab, SearchResultFilter.USERS)) page.outside.profiles.size + page.outside.bioProfiles.size else 0) +
            (if (SearchResultSections.shows(tab, SearchResultFilter.NOTES)) page.outside.notes.size else 0)

    /** The rows for [page]; the first [pinned] of [previous] keep their places. */
    fun rows(
        page: SearchPage,
        tab: SearchResultFilter = SearchResultFilter.ALL,
        foldOpen: Boolean = false,
        previous: List<SearchRow> = emptyList(),
        pinned: Int = 0,
    ): List<SearchRow> {
        val items = items(page, tab, foldOpen)
        val hasFold = outsideCount(page, tab) > 0
        val out = pinnedRows(previous.take(pinned), items, hasFold)
        val placed = out.mapTo(HashSet()) { it.key }
        val current = out.lastOrNull()?.section
        val order = listOfNotNull(current) + SearchSection.entries.filter { it != current }
        for (section in order) {
            val fresh = items[section].orEmpty().filter { it.key !in placed }
            if (section == SearchSection.OUTSIDE && hasFold && SearchRow.Fold.key !in placed) {
                out += SearchRow.Fold
            } else if (fresh.isNotEmpty() && section != current) {
                out += header(section, out)
            }
            out += fresh
            fresh.mapTo(placed) { it.key }
        }
        return withoutEmptyHeaders(out)
    }

    private fun items(page: SearchPage, tab: SearchResultFilter, foldOpen: Boolean): Map<SearchSection, List<SearchRow>> {
        val users = SearchResultSections.shows(tab, SearchResultFilter.USERS)
        val notes = SearchResultSections.shows(tab, SearchResultFilter.NOTES)
        fun people(list: List<FeedProfile>, s: SearchSection) = if (users) list.map { SearchRow.Person(s, it) } else emptyList()
        fun notes(list: List<FeedNote>, s: SearchSection) = if (notes) list.map { SearchRow.Note(s, it) } else emptyList()
        val outside = SearchSection.OUTSIDE
        return mapOf(
            SearchSection.USERS to people(page.inside.profiles, SearchSection.USERS),
            SearchSection.NOTES to notes(page.inside.notes, SearchSection.NOTES),
            SearchSection.BIO to people(page.inside.bioProfiles, SearchSection.BIO),
            outside to if (!foldOpen) emptyList() else
                people(page.outside.profiles, outside) + notes(page.outside.notes, outside) + people(page.outside.bioProfiles, outside),
            SearchSection.HASHTAGS to if (SearchResultSections.shows(tab, SearchResultFilter.HASHTAGS)) page.hashtags.map(SearchRow::Tag) else emptyList(),
            SearchSection.LINKS to if (SearchResultSections.shows(tab, SearchResultFilter.LINKS)) page.links.map(SearchRow::Link) else emptyList(),
        )
    }

    /** [rows] with their newest contents, less what no longer matches (someone you just blocked). */
    private fun pinnedRows(rows: List<SearchRow>, items: Map<SearchSection, List<SearchRow>>, hasFold: Boolean): MutableList<SearchRow> {
        if (rows.isEmpty()) return ArrayList()
        val live = HashMap<String, SearchRow>()
        for (list in items.values) for (row in list) live[row.key] = row
        return rows.mapNotNullTo(ArrayList()) { row ->
            when (row) {
                is SearchRow.Header -> row
                SearchRow.Fold -> row.takeIf { hasFold }
                // Kept under the header it has, even if a newer profile would sort it elsewhere.
                is SearchRow.Person -> (live[row.key] as? SearchRow.Person)?.copy(section = row.section)
                is SearchRow.Note -> (live[row.key] as? SearchRow.Note)?.copy(section = row.section)
                is SearchRow.Tag, is SearchRow.Link -> live[row.key]
            }
        }
    }

    private fun header(section: SearchSection, above: List<SearchRow>): SearchRow.Header {
        val seen = above.any { it is SearchRow.Header && it.title in setOf(section.title, section.more) }
        val title = if (seen || section == SearchSection.OUTSIDE) section.more else section.title
        // Counted up past any header still there: two rows with one key crash the list.
        val taken = above.mapTo(HashSet()) { it.key }
        val key = generateSequence(0) { it + 1 }.map { "head-$section-$it" }.first { it !in taken }
        return SearchRow.Header(section, title, key)
    }

    private fun withoutEmptyHeaders(rows: List<SearchRow>): List<SearchRow> = rows.filterIndexed { i, row ->
        row !is SearchRow.Header || rows.getOrNull(i + 1).let { it != null && it !is SearchRow.Header && it.section == row.section }
    }
}

/** The rows on screen, kept between updates of one query so [SearchRowPlan] can hold them still. */
internal class SearchRowsState {
    var rows: List<SearchRow> = emptyList()
        private set
    private var query: String? = null
    private var shape: Any? = null
    private var foldOpen = false

    /** True when the last [update] replaced one query's list with another's, which starts at its top. */
    var startedOver = false
        private set

    /**
     * [lastOnScreen]: index of the lowest row showing now, -1 for none. A new
     * query, tab or filter starts over; a tap on the fold's line ([foldTapped])
     * opens or closes it right there.
     */
    fun update(page: SearchPage, tab: SearchResultFilter, foldOpen: Boolean, foldTapped: Boolean, lastOnScreen: Int): List<SearchRow> {
        val nextShape = tab to page.filter
        val same = page.query == query && nextShape == shape
        // Not on the first list: coming back from a note keeps the scroll position.
        startedOver = !same && query != null
        var pinned = if (same) lastOnScreen + 1 else 0
        if (foldOpen != this.foldOpen && foldTapped) {
            val line = rows.indexOf(SearchRow.Fold)
            if (line >= 0) pinned = minOf(pinned, line + 1)
        }
        rows = SearchRowPlan.rows(page, tab, foldOpen, rows, pinned)
        query = page.query
        shape = nextShape
        this.foldOpen = foldOpen
        return rows
    }
}
