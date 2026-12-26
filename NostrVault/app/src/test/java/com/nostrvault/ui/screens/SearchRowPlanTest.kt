package com.nostrvault.ui.screens

import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.GlobalSearchResults
import com.nostrvault.data.model.SearchFilter
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Rows on screen don't move when more results arrive (search audit finding 6). */
class SearchRowPlanTest {
    private fun p(name: String) = FeedProfile(pubkey = name, name = name)
    private fun n(id: String) = FeedNote.fromEvent(id, "author", id, emptyList(), 1L, 1, null)
    private fun page(
        users: List<String> = emptyList(), notes: List<String> = emptyList(), bio: List<String> = emptyList(),
        outside: List<String> = emptyList(), tags: List<String> = emptyList(), query: String = "q",
    ) = SearchPage(
        query = query, inside = GlobalSearchResults(users.map(::p), notes.map(::n), bio.map(::p)),
        outside = GlobalSearchResults(outside.map(::p)), hashtags = tags,
    )

    /** Rows as short text: headers by title, the rest by key. */
    private fun List<SearchRow>.text() = map { if (it is SearchRow.Header) "[${it.title}]" else it.key }

    @Test fun peopleByNameThenNotesThenTheRest() {
        val rows = SearchRowPlan.rows(page(listOf("a"), listOf("1"), listOf("b"), listOf("z"), listOf("t")))
        assertEquals(listOf("[Users]", "p-a", "[Notes]", "n-1", "[More users]", "p-b", "outside-fold", "[Hashtags]", "tag-t"), rows.text())
        assertEquals(listOf("[Users]", "p-b"), SearchRowPlan.rows(page(bio = listOf("b"))).text())
    }

    @Test fun someoneRankedFirstArrivesBelowWhatIsOnScreen() {
        val before = SearchRowPlan.rows(page(listOf("b", "c", "d"), listOf("1")))
        // Three rows on screen: the header, b and c.
        val after = SearchRowPlan.rows(page(listOf("a", "b", "c", "d"), listOf("0", "1")), previous = before, pinned = 3)
        assertEquals(listOf("[Users]", "p-b", "p-c", "p-a", "p-d", "[Notes]", "n-0", "n-1"), after.text())
    }

    @Test fun aSectionAlreadyPassedGoesOnUnderMore() {
        val before = SearchRowPlan.rows(page(listOf("b"), listOf("1", "2"), outside = listOf("z")))
        val after = SearchRowPlan.rows(
            page(listOf("a", "b"), listOf("0", "1", "2"), outside = listOf("y", "z")), previous = before, pinned = before.size,
        )
        assertEquals(before.text(), after.text().take(before.size))
        assertEquals(listOf("[More users]", "p-a", "[More notes]", "n-0"), after.text().drop(before.size))
    }

    @Test fun everyRowOnScreenKeepsItsPlaceWhateverArrives() {
        val random = java.util.Random(7)
        repeat(300) {
            var users = listOf<String>(); var notes = listOf<String>(); var bio = listOf<String>(); var out = listOf<String>(); var tags = listOf<String>()
            var rows = emptyList<SearchRow>()
            var id = 0
            repeat(8) {
                fun List<String>.grown() = (this + List(random.nextInt(4)) { "x${id++}" }).shuffled(random)
                users = users.grown(); notes = notes.grown(); bio = bio.grown(); out = out.grown(); tags = tags.grown()
                val pinned = if (rows.isEmpty()) 0 else random.nextInt(rows.size + 1)
                val next = SearchRowPlan.rows(page(users, notes, bio, out, tags), foldOpen = true, previous = rows, pinned = pinned)
                assertEquals(rows.take(pinned).map { it.key }, next.take(pinned).map { it.key })
                assertEquals("no key twice", next.size, next.map { it.key }.toSet().size)
                val items = next.filter { it !is SearchRow.Header && it != SearchRow.Fold }
                assertEquals("nothing lost", users.size + notes.size + bio.size + out.size + tags.size, items.size)
                rows = next
            }
        }
    }

    @Test fun someoneBlockedGoesAndTakesAnEmptyHeaderAlong() {
        val before = SearchRowPlan.rows(page(listOf("a"), listOf("1")))
        val after = SearchRowPlan.rows(page(notes = listOf("1")), previous = before, pinned = before.size)
        assertEquals(listOf("[Notes]", "n-1"), after.text())
    }

    @Test fun aNewQueryStartsOverAndComingBackDoesNotScroll() {
        val state = SearchRowsState()
        state.update(page(listOf("b")), SearchResultFilter.ALL, foldOpen = false, foldTapped = false, lastOnScreen = -1)
        assertFalse("the first list keeps a restored scroll position", state.startedOver)
        val more = state.update(page(listOf("a", "b")), SearchResultFilter.ALL, false, false, lastOnScreen = 1)
        assertFalse(state.startedOver)
        assertEquals(listOf("[Users]", "p-b", "p-a"), more.text())
        val next = state.update(page(listOf("a", "b"), query = "qu"), SearchResultFilter.ALL, false, false, lastOnScreen = 2)
        assertTrue(state.startedOver)
        assertEquals(listOf("[Users]", "p-a", "p-b"), next.text())
        val filtered = state.update(page(listOf("a", "b"), query = "qu").copy(filter = SearchFilter(SearchFilter.Who.FOLLOWS)), SearchResultFilter.ALL, false, false, 2)
        assertTrue(state.startedOver)
        assertEquals(3, filtered.size)
    }

    @Test fun aTapOnTheFoldOpensItRightThere() {
        val state = SearchRowsState()
        val page = page(listOf("a"), outside = listOf("z"), tags = listOf("t"))
        state.update(page, SearchResultFilter.ALL, foldOpen = false, foldTapped = false, lastOnScreen = -1)
        val open = state.update(page, SearchResultFilter.ALL, foldOpen = true, foldTapped = true, lastOnScreen = 4)
        assertEquals(listOf("[Users]", "p-a", "outside-fold", "p-z", "[Hashtags]", "tag-t"), open.text())
        val closed = state.update(page, SearchResultFilter.ALL, foldOpen = false, foldTapped = true, lastOnScreen = 5)
        assertEquals(listOf("[Users]", "p-a", "outside-fold", "[Hashtags]", "tag-t"), closed.text())
    }
}
