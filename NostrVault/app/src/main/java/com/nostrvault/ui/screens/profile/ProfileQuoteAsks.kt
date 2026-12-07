package com.nostrvault.ui.screens.profile

import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.ui.components.NostrMentions
import kotlinx.coroutines.FlowPreview
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.debounce

/**
 * What a profile's list needs beyond its own notes: the notes it quotes,
 * their authors, and the people its notes mention (nostr:nprofile / npub).
 * Nothing asked for them, so quotes showed "Loading quoted note..." and then
 * "Quoted note unavailable" after 12 s, and mentions stayed raw text, unless
 * the feed happened to hold them (NV_PROFILE_LOAD_ANDROID 2026-12-07, fix 6).
 * The Hashtag screen does the same from its composable.
 */
internal object ProfileQuoteAsks {
    /** How long a burst of arriving notes is gathered into one ask. */
    const val GATHER_MS = 150L

    @OptIn(FlowPreview::class)
    suspend fun collect(
        notes: Flow<List<FeedNote>>,
        quoted: Flow<Map<String, FeedNote>>,
        profiles: () -> Map<String, FeedProfile>,
        askNotes: (List<String>) -> Unit,
        askPeople: (List<String>) -> Unit,
    ) {
        val askedNotes = HashSet<String>()
        val askedPeople = HashSet<String>()
        combine(notes, quoted) { n, q -> n to q }.debounce(GATHER_MS).collect { (n, q) ->
            val ids = n.flatMap { it.quotedEventIds }.distinct().filter { it !in q && askedNotes.add(it) }
            if (ids.isNotEmpty()) askNotes(ids)
            val known = profiles()
            val people = missingPeople(n, q, known).filter { askedPeople.add(it) }
            if (people.isNotEmpty()) askPeople(people)
        }
    }

    /** Quoted authors and mentioned people with no profile yet. */
    fun missingPeople(notes: List<FeedNote>, quoted: Map<String, FeedNote>, profiles: Map<String, FeedProfile>): List<String> =
        buildList {
            for (note in notes) {
                note.quotedEventIds.forEach { id -> quoted[id]?.pubkey?.let(::add) }
                addAll(NostrMentions.mentionedPubkeys(note.content))
            }
        }.distinct().filter { it.length == 64 && profiles[it] == null }
}
