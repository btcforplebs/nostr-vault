package com.nostrvault.ui.screens

import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.SearchTermMatcher
import com.nostrvault.data.model.SearchWireMessage
import com.nostrvault.service.GlobalSearchSession
import com.nostrvault.ui.navigation.VaultSearchRequest
import com.nostrvault.ui.screens.SearchEmptyText.State
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** What an empty search page says, and when it points at the Vault (search audit finding 8). */
class SearchNothingYetTest {

    @Test fun afterTwoSecondsItSaysNothingSoFarWhileServersFinish() {
        assertEquals(2_000L, SearchEmptyText.PATIENCE_MS)
        assertEquals(State.SPINNER, SearchEmptyText.state(isSearching = true, waited = false, lookingUpNote = false))
        assertEquals(State.NOTHING_SO_FAR, SearchEmptyText.state(isSearching = true, waited = true, lookingUpNote = false))
        assertEquals(State.NO_RESULTS, SearchEmptyText.state(isSearching = false, waited = true, lookingUpNote = false))
        // A pasted note keeps "Looking up note...": it is one lookup, not a search.
        assertEquals(State.SPINNER, SearchEmptyText.state(isSearching = true, waited = true, lookingUpNote = true))
    }

    @Test fun theVaultLineCounts() {
        assertNull(SearchEmptyText.vaultLine(0))
        assertEquals("1 in your Vault", SearchEmptyText.vaultLine(1))
    }

    @Test fun onlyNotesThisDeviceHoldsCountForTheVault() {
        val session = GlobalSearchSession(
            query = "sunset", matcher = SearchTermMatcher.create("sunset")!!,
            plan = GlobalSearchSession.Plan(null, null, emptyList()),
            own = emptySet(), follows = emptySet(), verifyEvent = { true },
        )
        fun event(c: Char) = SearchWireMessage.Event("s", c.toString().repeat(64), "b".repeat(64), 1, "sunset", 1_700_000_000L, emptyList(), "")
        session.accept("wss://service.example", event('1'), verify = false)
        session.accept("wss://service.example", event('2'), verify = false)
        session.accept(GlobalSearchSession.PHONE_SOURCE_ID, event('2'), verify = true)
        val notes: List<FeedNote> = session.publish(running = false).notes
        assertEquals(2, notes.size)
        assertEquals(listOf("2".repeat(64)), session.onPhone(notes).map { it.id })
    }

    @Test fun aVaultSearchRequestIsTakenOnce() {
        VaultSearchRequest.open("sunset")
        assertEquals("sunset", VaultSearchRequest.take())
        assertNull(VaultSearchRequest.take())
    }
}
