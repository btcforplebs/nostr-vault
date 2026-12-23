package com.nostrvault.service

import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.MessageRef
import com.nostrvault.data.model.QuoteRef
import com.nostrvault.relay.VerifiedEvents
import com.nostrvault.ui.navigation.CarriedEvent
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.putJsonArray
import kotlinx.serialization.json.add

/** What the card of a post linked in a message knows. */
sealed interface MessageCardState {
    data object TapToLoad : MessageCardState
    /** Your own relays are being asked. */
    data object Loading : MessageCardState
    data class Filled(val note: FeedNote) : MessageCardState
    data object NotOnYourRelays : MessageCardState
    /** The author's relays are being asked. */
    data object LoadingFromAuthor : MessageCardState
    data object NotOnAuthorsRelays : MessageCardState
    data object Deleted : MessageCardState
}

/** Where a card's post may be read from ([AppMessageCardSource] in the app). */
interface MessageCardSource {
    /** The account in use: another account's own relays may have what these don't. */
    fun account(): String
    /** The post when it is already in memory. */
    fun held(key: String): FeedNote?
    fun isDeleted(id: String): Boolean
    /** The relay inside this app, by its loopback address; empty when the account's vault is elsewhere. */
    fun deviceRelays(): List<String>
    fun ownRelays(): List<String>
    suspend fun authorRelays(author: String): List<String>
    /** The verified events [relays], and only those, have for [filter]; [onAnswered] when one of them answered. */
    suspend fun ask(filter: JsonObject, relays: List<String>, onAnswered: () -> Unit): List<CarriedEvent>
}

/**
 * The cards of the posts linked in messages.
 *
 * Drawing one reads this device and nothing else: what is in memory, and the
 * relay inside the app. A tap ([load]) asks your own relays. A second, separate
 * tap ([loadFromAuthor]) asks the author's. A relay named inside the link is
 * never asked: whoever sent the message picked it.
 *
 * Kept in memory only: which links a private message held is not written down.
 */
class MessageCards(private val source: MessageCardSource, private val scope: CoroutineScope) {
    private val cards = object : LinkedHashMap<String, MutableStateFlow<MessageCardState>>(64, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, MutableStateFlow<MessageCardState>>?) = size > MAX
    }

    /** By account, link and claimed author: a link that names the wrong author can't change another link's card. */
    private fun card(ref: MessageRef): MutableStateFlow<MessageCardState> = synchronized(cards) {
        cards.getOrPut("${source.account()}|${ref.author.orEmpty()}|${ref.key}") { MutableStateFlow(MessageCardState.TapToLoad) }
    }

    /** [ref]'s card, filled at once when the post is in memory. Asks no relay. */
    fun state(ref: MessageRef): StateFlow<MessageCardState> {
        val card = card(ref)
        when (val now = card.value) {
            is MessageCardState.Filled -> if (source.isDeleted(now.note.id)) card.value = MessageCardState.Deleted
            MessageCardState.TapToLoad -> source.held(ref.key)?.let { card.value = shown(it) }
            else -> Unit
        }
        return card
    }

    /** Fills [ref]'s card from the relay inside the app, if it has the post. No other relay is asked. */
    suspend fun lookOnDevice(ref: MessageRef) {
        val card = card(ref)
        val relays = source.deviceRelays()
        if (card.value != MessageCardState.TapToLoad || relays.isEmpty() || !ref.isReadable()) return
        val found = read(ref, relays) {} ?: return
        card.update { if (it is MessageCardState.Filled || it == MessageCardState.Deleted) it else found }
    }

    /** "Tap to load": your own relays, and only those. */
    fun load(ref: MessageRef) = ask(ref, MessageCardState.TapToLoad, MessageCardState.Loading) {
        var answered = false
        read(ref, source.ownRelays()) { answered = true }
            // Offline, or none of them reachable: nothing was learned, so it can be tapped again.
            ?: if (answered) MessageCardState.NotOnYourRelays else MessageCardState.TapToLoad
    }

    /** "Look on the author's relays": the public ones their own relay list names. */
    fun loadFromAuthor(ref: MessageRef) {
        val author = ref.author ?: return
        ask(ref, MessageCardState.NotOnYourRelays, MessageCardState.LoadingFromAuthor) {
            read(ref, publicRelays(source.authorRelays(author)).distinct().take(MAX_AUTHOR_RELAYS)) {} ?: MessageCardState.NotOnAuthorsRelays
        }
    }

    private fun ask(ref: MessageRef, from: MessageCardState, busy: MessageCardState, read: suspend () -> MessageCardState) {
        val card = card(ref)
        if (!card.compareAndSet(from, busy)) return
        scope.launch {
            val next = try {
                if (ref.isReadable()) read() else MessageCardState.NotOnYourRelays
            } catch (e: CancellationException) {
                card.compareAndSet(busy, from)
                throw e
            } catch (e: Exception) {
                from
            }
            card.compareAndSet(busy, next)
        }
    }

    /** The post, or that its author deleted it; null when [relays] have neither. */
    private suspend fun read(ref: MessageRef, relays: List<String>, onAnswered: () -> Unit): MessageCardState? {
        if (relays.isEmpty()) return null
        val post = source.ask(postFilter(ref), relays, onAnswered).filter { names(ref, it) }
            .maxWithOrNull(compareBy<CarriedEvent> { it.createdAt }.thenByDescending { it.id })
        val author = post?.pubkey ?: ref.author
        if (author != null) {
            for (filter in deletionFilters(ref, post, author)) {
                if (source.ask(filter, relays, onAnswered).any { deletes(it, ref, post, author) }) return MessageCardState.Deleted
            }
        }
        return post?.let { shown(FeedNote.fromEvent(it.id, it.pubkey, it.content, it.tags, it.createdAt, it.kind)) }
    }

    private fun shown(note: FeedNote): MessageCardState =
        if (source.isDeleted(note.id)) MessageCardState.Deleted else MessageCardState.Filled(note)

    companion object {
        private const val MAX = 500
        private const val MAX_AUTHOR_RELAYS = 8

        /** An event by id, or an addressable event: a link naming a profile, a relay list or the like is not a post. */
        private fun MessageRef.isReadable(): Boolean = when (val key = QuoteRef.key(key)) {
            is QuoteRef.Key.Event -> true
            is QuoteRef.Key.Address -> QuoteRef.isLinkableKind(key.coordinate.kind)
            null -> false
        }

        private fun coordinate(ref: MessageRef): QuoteRef.Coordinate? = (QuoteRef.key(ref.key) as? QuoteRef.Key.Address)?.coordinate

        /** `kind:pubkey:d`, as an `a` tag writes it. */
        private fun address(c: QuoteRef.Coordinate) = "${c.kind}:${c.pubkey}:${c.dTag}"

        private fun postFilter(ref: MessageRef): JsonObject {
            val c = coordinate(ref) ?: return buildJsonObject { putJsonArray("ids") { add(ref.key) } }
            return buildJsonObject {
                putJsonArray("kinds") { add(c.kind) }
                putJsonArray("authors") { add(c.pubkey) }
                putJsonArray("#d") { add(c.dTag) }
            }
        }

        private fun names(ref: MessageRef, event: CarriedEvent): Boolean {
            val c = coordinate(ref) ?: return event.id == ref.key
            return event.kind == c.kind && event.pubkey == c.pubkey &&
                event.tags.firstOrNull { it.firstOrNull() == "d" }?.getOrNull(1).orEmpty() == c.dTag
        }

        private fun deletionFilters(ref: MessageRef, post: CarriedEvent?, author: String): List<JsonObject> {
            fun filter(tag: String, value: String) = buildJsonObject {
                putJsonArray("kinds") { add(DeletedNotes.REQUEST_KIND) }
                putJsonArray("authors") { add(author) }
                putJsonArray(tag) { add(value) }
            }
            val c = coordinate(ref)
            return listOfNotNull(
                (post?.id ?: ref.key.takeIf { c == null })?.let { filter("#e", it) },
                c?.let { filter("#a", address(it)) },
            )
        }

        /** Whether [event] is the author's own request to delete it: by id, or by address when no older than the post. */
        private fun deletes(event: CarriedEvent, ref: MessageRef, post: CarriedEvent?, author: String): Boolean {
            if (event.kind != DeletedNotes.REQUEST_KIND || event.pubkey != author) return false
            val c = coordinate(ref)
            val id = post?.id ?: ref.key.takeIf { c == null }
            return event.tags.any { tag ->
                when (tag.firstOrNull()) {
                    "e" -> id != null && tag.getOrNull(1) == id
                    "a" -> c != null && tag.getOrNull(1) == address(c) && (post == null || event.createdAt >= post.createdAt)
                    else -> false
                }
            }
        }
    }
}

/** [MessageCardSource] over the app's feed cache, its relay and the account's relay lists. */
class AppMessageCardSource(private val feed: FeedService, private val nostr: NostrService) : MessageCardSource {
    private val config get() = feed.configStore.config.value

    override fun account(): String = nostr.activeHexPubkey
    override fun held(key: String): FeedNote? = feed.quotedNoteFor(key)
    override fun isDeleted(id: String): Boolean = feed.isDeleted(id)

    override fun deviceRelays(): List<String> =
        listOfNotNull(config.nostrURL, config.localRelayURL("feed")).distinct().filter(::isThisDevice)

    override fun ownRelays(): List<String> =
        (listOfNotNull(config.nostrURL, config.localRelayURL("feed")) + config.activeFeedRelays + config.activeInboxRelays + config.activeBlastrRelays)
            .distinctBy { it.trimEnd('/').lowercase() }

    override suspend fun authorRelays(author: String): List<String> =
        nostr.outboxRelays.value[author]?.takeIf { it.isNotEmpty() } ?: nostr.lookupAuthorRelayList(author)?.second.orEmpty()

    override suspend fun ask(filter: JsonObject, relays: List<String>, onAnswered: () -> Unit): List<CarriedEvent> =
        nostr.queryRawEvents(listOf(filter.toString()), relays, onAnswered = onAnswered)
            .filter { VerifiedEvents.verify(it) }
            .mapNotNull(::carried)

    companion object {
        /** Only a true loopback address: an account whose vault is another computer asks it on a tap, not while drawing. */
        internal fun isThisDevice(url: String): Boolean =
            url.substringAfter("://", "").substringBefore('/').substringBeforeLast(':').lowercase() in setOf("127.0.0.1", "localhost")

        internal fun carried(event: JsonObject): CarriedEvent? {
            fun text(name: String) = (event[name] as? JsonPrimitive)?.contentOrNull
            return CarriedEvent(
                id = text("id") ?: return null,
                pubkey = text("pubkey") ?: return null,
                createdAt = (event["created_at"] as? JsonPrimitive)?.longOrNull ?: return null,
                kind = (event["kind"] as? JsonPrimitive)?.intOrNull ?: return null,
                tags = (event["tags"] as? JsonArray).orEmpty().mapNotNull { tag ->
                    (tag as? JsonArray)?.map { (it as? JsonPrimitive)?.contentOrNull.orEmpty() }
                },
                content = text("content").orEmpty(),
            )
        }
    }
}
