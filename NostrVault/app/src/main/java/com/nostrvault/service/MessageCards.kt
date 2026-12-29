package com.nostrvault.service

import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.MessageRef
import com.nostrvault.data.model.QuoteRef
import com.nostrvault.relay.DMInbox
import com.nostrvault.relay.DesktopVaultsLists
import com.nostrvault.relay.HavenConfig
import com.nostrvault.relay.VerifiedEvents
import com.nostrvault.relay.desktopVaultsInEffect
import com.nostrvault.ui.navigation.CarriedEvent
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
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
    /** Whether [url] is on this device: it answers offline too, so its answer says nothing about your other relays. */
    fun isOnDevice(url: String): Boolean
    /** Whether [url] is a vault of yours, on this device or another. */
    fun isVault(url: String): Boolean
    /** The relays [author]'s own relay list names; without [askVaults], no vault is asked for that list. */
    suspend fun authorRelays(author: String, askVaults: Boolean): List<String>
    /** The verified events [relays], and only those, have for [filter]; [onAnswered] when one of them answered. */
    suspend fun ask(filter: JsonObject, relays: List<String>, onAnswered: () -> Unit): List<CarriedEvent>
}

/**
 * The cards of the posts linked in messages.
 *
 * Drawing one reads this device and nothing else: what is in memory, and the
 * relay inside the app. A tap ([load]) asks your own relays. A second, separate
 * tap ([loadFromAuthor]) asks the author's. A relay named inside the link is
 * never asked: whoever sent the message picked it. Nor is a vault, for a link
 * that names no post ([vaultMayBeAsked]).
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
            // It may have come into the feed since the last look, too.
            MessageCardState.TapToLoad, MessageCardState.NotOnYourRelays, MessageCardState.NotOnAuthorsRelays -> source.held(ref.key)?.let { card.value = shown(it) }
            else -> Unit
        }
        return card
    }

    /** Fills [ref]'s card from the relay inside the app, if it has the post. No other relay is asked. */
    suspend fun lookOnDevice(ref: MessageRef) {
        val card = card(ref)
        val relays = source.deviceRelays()
        if (card.value != MessageCardState.TapToLoad || relays.isEmpty() || !ref.vaultMayBeAsked()) return
        val found = read(ref, relays) {} ?: return
        card.update { if (it is MessageCardState.Filled || it == MessageCardState.Deleted) it else found }
    }

    /** "Tap to load": your own relays, and only those. */
    fun load(ref: MessageRef) = ask(ref, MessageCardState.TapToLoad, MessageCardState.Loading) {
        var answered = false
        read(ref, allowed(ref, source.ownRelays())) { answered = true }
            // Offline, or none outside this device reachable: nothing was learned, so it can be tapped again.
            ?: if (answered) MessageCardState.NotOnYourRelays else MessageCardState.TapToLoad
    }

    /** "Look on the author's relays": the public ones their own relay list names. None answered: back to the button. */
    fun loadFromAuthor(ref: MessageRef) {
        val author = ref.author ?: return
        ask(ref, MessageCardState.NotOnYourRelays, MessageCardState.LoadingFromAuthor) {
            val theirs = allowed(ref, publicRelays(source.authorRelays(author, askVaults = ref.vaultMayBeAsked())))
            var answered = false
            read(ref, theirs.distinct().take(MAX_AUTHOR_RELAYS)) { answered = true }
                ?: if (answered) MessageCardState.NotOnAuthorsRelays else MessageCardState.NotOnYourRelays
        }
    }

    /** [relays] that may be asked for [ref]: no vault when [vaultMayBeAsked] says so. */
    private fun allowed(ref: MessageRef, relays: List<String>): List<String> =
        if (ref.vaultMayBeAsked()) relays else relays.filterNot(source::isVault)

    private fun ask(ref: MessageRef, from: MessageCardState, busy: MessageCardState, read: suspend () -> MessageCardState) {
        val card = card(ref)
        if (!card.compareAndSet(from, busy)) return
        scope.launch {
            val next = try {
                read()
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
        val post = askAll(postFilter(ref), relays, onAnswered).filter { names(ref, it) }
            .maxWithOrNull(compareBy<CarriedEvent> { it.createdAt }.thenByDescending { it.id })
        // An address holds its author. The author an nevent names is only the sender's word, so
        // whose delete counts is known once the post itself is here.
        val author = post?.pubkey ?: coordinate(ref)?.pubkey
        if (author != null) {
            for (filter in deletionFilters(ref, post, author)) {
                if (askAll(filter, relays, onAnswered).any { deletes(it, ref, post, author) }) return MessageCardState.Deleted
            }
        }
        return post?.let { shown(FeedNote.fromEvent(it.id, it.pubkey, it.content, it.tags, it.createdAt, it.kind)) }
    }

    /** What [relays] have for [filter]; [onAnswered] only when one that isn't on this device answered. */
    private suspend fun askAll(filter: JsonObject, relays: List<String>, onAnswered: () -> Unit): List<CarriedEvent> = coroutineScope {
        val (here, away) = relays.partition(source::isOnDevice)
        val held = async { if (here.isEmpty()) emptyList() else source.ask(filter, here) {} }
        (if (away.isEmpty()) emptyList() else source.ask(filter, away, onAnswered)) + held.await()
    }

    private fun shown(note: FeedNote): MessageCardState =
        if (source.isDeleted(note.id)) MessageCardState.Deleted else MessageCardState.Filled(note)

    companion object {
        private const val MAX = 500
        private const val MAX_AUTHOR_RELAYS = 8

        /**
         * An event by id, or an addressable event. A vault asked for someone's relay list goes on to ask other
         * relays for it, so a link naming that, a profile or the like waits for a tap and skips every vault.
         */
        private fun MessageRef.vaultMayBeAsked(): Boolean = when (val key = QuoteRef.key(key)) {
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
                // One per author, so it is stored without a `d` tag and would not match an empty one.
                if (c.dTag.isNotEmpty() || !isReplaceable(c.kind)) putJsonArray("#d") { add(c.dTag) }
            }
        }

        /** NIP-01: an author has one event of these kinds, not one per `d` tag. */
        private fun isReplaceable(kind: Int) = kind == 0 || kind == 3 || kind in 10000..19999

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
                post?.let { filter("#e", it.id) },
                c?.let { filter("#a", address(it)) },
            )
        }

        /** Whether [event] is the author's own request to delete it: by id, or by address when no older than the post. */
        private fun deletes(event: CarriedEvent, ref: MessageRef, post: CarriedEvent?, author: String): Boolean {
            if (event.kind != DeletedNotes.REQUEST_KIND || event.pubkey != author) return false
            val c = coordinate(ref)
            return event.tags.any { tag ->
                when (tag.firstOrNull()) {
                    "e" -> post != null && tag.getOrNull(1) == post.id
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

    override fun isOnDevice(url: String): Boolean = isThisDevice(url)

    override fun isVault(url: String): Boolean = isVault(url, config)

    override suspend fun authorRelays(author: String, askVaults: Boolean): List<String> =
        nostr.outboxRelays.value[author]?.takeIf { it.isNotEmpty() }
            ?: (if (askVaults) nostr.lookupAuthorRelayList(author)?.second else relayListWithoutVaults(author)).orEmpty()

    /** What [lookupAuthorRelayList] does, on the same relays less the vaults: that one always asks them too. */
    private suspend fun relayListWithoutVaults(author: String): List<String>? {
        val relays = ProfileIndexers.lookupRelays(
            config.activeBlastrRelays + NostrService.PROFILE_RELAYS + config.readRelays.filterNot(::isVault).take(3),
        ).filterNot(::isVault)
        val filter = buildJsonObject {
            putJsonArray("kinds") { add(RELAY_LIST_KIND) }
            putJsonArray("authors") { add(author) }
        }
        return ask(filter, relays) {}.filter { it.kind == RELAY_LIST_KIND && it.pubkey == author }.maxByOrNull { it.createdAt }
            ?.let { nostr.profileRepository.parseRelayListTags(it.tags).second }
    }

    override suspend fun ask(filter: JsonObject, relays: List<String>, onAnswered: () -> Unit): List<CarriedEvent> =
        nostr.queryRawEvents(listOf(filter.toString()), relays, onAnswered = onAnswered)
            .filter { VerifiedEvents.verify(it) }
            .mapNotNull(::carried)

    companion object {
        private const val RELAY_LIST_KIND = 10002

        /**
         * Whether [url] is on the same host as a vault in [config], under any port or path, or only reachable on a
         * home network, where a relay may be one. Asking one relay fewer beats asking a vault.
         */
        internal fun isVault(url: String, config: HavenConfig): Boolean {
            val host = host(url) ?: return true
            if (DMInbox.isPrivateNetworkHost(host) || host == "fips" || host.endsWith(".fips")) return true
            val vaults = listOf(config.nostrURL, config.macRelayURL) +
                config.desktopVaultsInEffect.map { it.httpsURL } + config.fipsMesh.devices.map { it.domain }
            return vaults.any { it != null && host(it) == host }
        }

        private fun host(url: String): String? {
            val host = DesktopVaultsLists.hostKey(url)?.substringAfterLast('@') ?: return null
            return (if (host.startsWith("[")) host.substringBefore(']') + "]" else host.substringBefore(':'))
                .trimEnd('.').ifEmpty { null }
        }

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
