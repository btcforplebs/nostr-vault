package com.nostrvault.ui.screens.profile

import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.FeedProfile
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * A profile's list asks for the notes it quotes, their authors and the
 * people it mentions. Before, nothing did: quotes turned into "Quoted note
 * unavailable" after 12 s and nprofile mentions stayed raw text.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class ProfileQuoteAsksTest {
    private val quotedId = "e".repeat(64)
    private val quotedAuthor = "a".repeat(64)
    // NIP-19's own nprofile example.
    private val mentioned = "3bf0c63fcb93463407af97a5e5ee64fa883d107ef9e558472c4eb9aaaefa459d"
    private val nprofile =
        "nprofile1qqsrhuxx8l9ex335q7he0f09aej04zpazpl0ne2cgukyawd24mayt8gpp4mhxue69uhhytnc9e3k7mgpz4mhxue69uhkg6nzv9ejuumpv34kytnrdaksjlyr9p"

    private fun note(id: String, content: String, quotes: List<String> = emptyList()) =
        FeedNote.fromEvent(id = id, pubkey = "p".repeat(64), content = content, tags = emptyList(), createdAt = 1_700_000_000L, kind = 1, verify = { true })
            .copy(quotedEventIds = quotes)

    @Test fun quotesThenTheirAuthorsAndMentionsAreAskedOnce() = runTest {
        val notes = MutableStateFlow(listOf(note("1".repeat(64), "see nostr:$nprofile", listOf(quotedId))))
        val quoted = MutableStateFlow<Map<String, FeedNote>>(emptyMap())
        val profiles = mutableMapOf<String, FeedProfile>()
        val askedNotes = mutableListOf<List<String>>()
        val askedPeople = mutableListOf<List<String>>()
        val job = launch { ProfileQuoteAsks.collect(notes, quoted, { profiles }, { askedNotes += it }, { askedPeople += it }) }

        advanceTimeBy(ProfileQuoteAsks.GATHER_MS + 1); runCurrent()
        assertEquals(listOf(listOf(quotedId)), askedNotes)
        assertEquals(listOf(listOf(mentioned)), askedPeople)

        // The quoted note lands: its author is asked, the note is not asked again.
        quoted.value = mapOf(quotedId to note(quotedId, "hi").copy(pubkey = quotedAuthor))
        advanceTimeBy(ProfileQuoteAsks.GATHER_MS + 1); runCurrent()
        assertEquals(1, askedNotes.size)
        assertEquals(listOf(listOf(mentioned), listOf(quotedAuthor)), askedPeople)

        // More notes arriving don't repeat the asks.
        notes.value = notes.value + note("2".repeat(64), "plain")
        advanceTimeBy(ProfileQuoteAsks.GATHER_MS + 1); runCurrent()
        assertEquals(1, askedNotes.size)
        assertEquals(2, askedPeople.size)
        job.cancel()
    }

    @Test fun cachedPeopleAreNotAsked() {
        val n = note("1".repeat(64), "nostr:$nprofile")
        assertEquals(emptyList<String>(), ProfileQuoteAsks.missingPeople(listOf(n), emptyMap(), mapOf(mentioned to FeedProfile(pubkey = mentioned))))
    }
}
