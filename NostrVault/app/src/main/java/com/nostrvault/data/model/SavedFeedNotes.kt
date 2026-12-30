package com.nostrvault.data.model

import com.nostrvault.relay.HavenQuoteDecoder
import kotlinx.serialization.KSerializer
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder

/**
 * Notes read back from a saved feed or profile page. [FeedNote.quotedEventIds] is
 * saved with the note, and up to 3.5.4 it also held codes written without `nostr:`:
 * read as saved, those would keep their frame and be fetched.
 */
object SavedFeedNotes : KSerializer<List<FeedNote>> {
    private val list = ListSerializer(FeedNote.serializer())
    override val descriptor = list.descriptor
    override fun serialize(encoder: Encoder, value: List<FeedNote>) = list.serialize(encoder, value)
    override fun deserialize(decoder: Decoder): List<FeedNote> = list.deserialize(decoder).map(::withoutPlainQuotes)

    /** [note] without the quotes its text only names as a plain code. */
    internal fun withoutPlainQuotes(note: FeedNote): FeedNote {
        if (note.quotedEventIds.isEmpty()) return note
        val plain = BareNostrRefs.posts(note.content).mapNotNullTo(HashSet()) { QuoteRef.resolve(it.code, HavenQuoteDecoder) }
        if (plain.isEmpty()) return note
        plain -= QuoteRef.resolvedIdentifiers(note.content, HavenQuoteDecoder).toSet()
        val kept = note.quotedEventIds.filterNot { it in plain }
        return if (kept.size == note.quotedEventIds.size) note else note.copy(quotedEventIds = kept)
    }
}
