package com.nostrvault.data.model

import com.nostrvault.data.model.groups.Bech32Tlv
import com.nostrvault.data.model.groups.GroupKinds
import com.nostrvault.data.model.groups.GroupLink
import com.nostrvault.data.model.groups.GroupPostLinks
import com.nostrvault.relay.HavenBridge
import com.nostrvault.service.DMFile
import com.nostrvault.ui.navigation.ProfileWebLink
import com.nostrvault.util.NoteInvoices
import com.nostrvault.util.findAllOnce

/**
 * A post, article, stream, song or list linked in a message: what its card is
 * called and what it asks for. Everything here is read from the link itself.
 * A relay named inside the link is dropped: whoever sent the message picked it.
 */
data class MessageRef(
    /** The `note1…`, `nevent1…` or `naddr1…`, lower case. */
    val code: String,
    /** The lookup key ([QuoteRef.key]): an event id or an address. */
    val key: String,
    /** Who the link says wrote it; null when it doesn't say. */
    val author: String?,
    /** The kind the link names; null for a note, or an nevent without one. */
    val kind: Int?,
) {
    val label: String get() = MessageLinks.kindLabel(kind)
}

/**
 * The links in a chat message (one-to-one, private group, group chat): people,
 * posts, groups, web pages, audio files, invoices and Cashu tokens. Nothing here reads a relay. The labels and
 * rules are the same on iPhone, Mac and web.
 */
object MessageLinks {
    /** At most this many cards and rows under one message; any more show as their label in the text. */
    const val MAX_CARDS = 10

    sealed class Token {
        data class Text(val text: String) : Token()
        /** [shared]: written as this app's own profile link. */
        data class Person(val identifier: String, val pubkey: String?, val shared: Boolean = false) : Token()
        /** [plain]: the code without `nostr:`, a short link in the words instead of a card. */
        data class Post(val ref: MessageRef, val plain: Boolean = false) : Token()
        data class Group(val link: String, val invite: GroupLink.Invite) : Token()
        data class Web(val url: String) : Token()
        /** An audio file ([isAudio]); a locked one keeps its whole [DMFile] link. */
        data class Audio(val url: String) : Token()
        /** A Lightning invoice, as the feed reads one ([NoteInvoices]). */
        data class Invoice(val match: NoteInvoices.Match) : Token()
        /** A Cashu token (`cashuA…`, `cashuB…`), without its `cashu:`. */
        data class Cashu(val token: String) : Token()
        /** A `nostr:` code that doesn't read. */
        data class Unreadable(val code: String) : Token()
    }

    /** A message as its bubble draws it: the words, and under them its cards and rows in the order written. */
    data class Parsed(val words: List<Token>, val items: List<Token>) {
        /** The posts among them. */
        val cards: List<MessageRef> get() = items.filterIsInstance<Token.Post>().map { it.ref }
    }

    /** What makes two links the same card, or null for one that stays in the words. */
    internal fun itemKey(token: Token): String? = when (token) {
        is Token.Post -> token.ref.key.takeUnless { token.plain }
        is Token.Audio -> token.url
        is Token.Invoice -> token.match.invoice
        is Token.Cashu -> token.token
        else -> null
    }

    /**
     * Web and group app links, `nostr:` codes, and the same codes on their own.
     * A bare code must not be part of a word, a path or an address
     * (`npub1…@host`); an `@` before a code goes with it.
     */
    private val TOKEN = Regex(
        """https?://[^\s<>"]+|nostrvault://group\?[^\s<>"]+""" +
            """|@?nostr:(?:npub|nprofile|note|nevent|naddr)1[a-z0-9]+""" +
            """|(?<![A-Za-z0-9_/:.=?&#%+~@-])@?(?:npub|nprofile|note|nevent|naddr)1[02-9ac-hj-np-z]+(?![A-Za-z0-9_@]|\.[A-Za-z0-9])""" +
            // An invoice as NoteInvoices finds one; it is read there.
            """|(?<![0-9a-z])(?:lightning:(?://)?)?ln(?:bcrt|bc|tbs|tb)[0-9]*[munp]?1[02-9ac-hj-np-z]{117,}(?![0-9a-z])""" +
            """|(?<![A-Za-z0-9])(?:cashu:(?://)?)?(?-i:cashu[AB])[A-Za-z0-9+/_-]{40,}={0,2}""",
        RegexOption.IGNORE_CASE,
    )

    private val CASHU_PREFIX = Regex("^cashu:(?://)?", RegexOption.IGNORE_CASE)

    /** A Nostr code inside something longer, such as a web page's address. */
    private val CODE = Regex("""(?:npub|nprofile|note|nevent|naddr)1[02-9ac-hj-np-z]{20,}""", RegexOption.IGNORE_CASE)

    fun hasCode(text: String): Boolean = CODE.containsMatchIn(text)

    /** What a link is called, from its kind alone. */
    fun kindLabel(kind: Int?): String = when (kind) {
        null, 1, 6, 16, 20, 21, 22, 1068, 1111, 1222, 9802, 34235, 34236 -> "Post"
        30023, 30024 -> "Article"
        LiveStream.KIND -> "Live stream"
        36787, 31337 -> "Song"
        30054 -> "Podcast"
        in 30000..30007, 30015, 30030, 34139, 39089, 39092 -> "List"
        30018, 30020, 30402, 30403 -> "Listing"
        GroupKinds.METADATA -> "Group"
        else -> "Nostr link"
    }

    /** The post [code] names, or null when it isn't one or doesn't read. */
    fun ref(code: String): MessageRef? {
        val c = code.lowercase()
        return when {
            c.startsWith("note1") -> HavenBridge.decodeNote(c)?.let { MessageRef(c, it, null, null) }
            c.startsWith("nevent1") -> {
                val payload = Bech32Tlv.decode(c, "nevent") ?: return null
                QuoteRef.eventPointerFromNeventTlv(payload)?.let { MessageRef(c, it.id, it.author, kindIn(payload)) }
            }
            c.startsWith("naddr1") ->
                HavenBridge.decodeNaddr(c)?.let { MessageRef(c, QuoteRef.format(it), it.pubkey, it.kind) }
            else -> null
        }
    }

    /** The kind an nevent's payload names (NIP-19 type 3), if any. */
    private fun kindIn(payload: ByteArray): Int? {
        var i = 0
        while (i + 2 <= payload.size) {
            val type = payload[i].toInt() and 0xFF
            val length = payload[i + 1].toInt() and 0xFF
            i += 2
            if (i + length > payload.size) return null
            if (type == 3 && length == 4) return (i until i + 4).fold(0) { acc, j -> (acc shl 8) or (payload[j].toInt() and 0xFF) }
            i += length
        }
        return null
    }

    /** [text] as words and links, in order; the words are as written. */
    fun tokens(text: String): List<Token> {
        // Every link holds "://", every code a "1" and every token "cashu": most messages have none of them.
        if ("://" !in text && '1' !in text && "cashu" !in text) return if (text.isEmpty()) emptyList() else listOf(Token.Text(text))
        val out = mutableListOf<Token>()
        val plain = StringBuilder()
        fun flush() { if (plain.isNotEmpty()) { out += Token.Text(plain.toString()); plain.clear() } }
        var at = 0
        for (match in TOKEN.findAllOnce(text)) {
            val invoice = NoteInvoices.find(match.value).firstOrNull()?.takeIf { it.raw == match.value }
            val cashu = match.value.replaceFirst(CASHU_PREFIX, "").takeIf { it.startsWith("cashuA") || it.startsWith("cashuB") }
            val written = if (invoice == null && cashu == null && match.value.contains("://")) trimLink(match.value) else match.value
            val token = invoice?.let { Token.Invoice(it) } ?: cashu?.let { Token.Cashu(it) } ?: token(written)
            plain.append(text, at, match.range.first)
            at = match.range.first + written.length
            if (token == null) plain.append(written) else { flush(); out += token }
        }
        plain.append(text, at, text.length)
        flush()
        return out
    }

    private fun token(written: String): Token? {
        if (written.contains("://")) {
            GroupPostLinks.invite(written)?.let { return Token.Group(written, it) }
            if (written.startsWith("nostrvault:", ignoreCase = true)) return null
            ProfileWebLink.idFrom(written)?.let { id -> person(id, shared = true)?.let { return it } }
            threadCode(written)?.let { return Token.Post(it) }
            return if (isAudio(written)) Token.Audio(written) else Token.Web(written)
        }
        val body = written.removePrefix("@")
        val prefixed = body.startsWith("nostr:", ignoreCase = true)
        val code = (if (prefixed) body.substring(6) else body).lowercase()
        if (code.startsWith("npub1") || code.startsWith("nprofile1")) {
            return person(code, shared = false) ?: if (prefixed) Token.Person(code, null) else null
        }
        if (GroupPostLinks.isGroupNaddr(code)) {
            val link = "nostr:$code"
            GroupPostLinks.invite(link)?.let { return Token.Group(link, it) }
        }
        return ref(code)?.let { Token.Post(it, plain = !prefixed) } ?: if (prefixed) Token.Unreadable(code) else null
    }

    private fun person(id: String, shared: Boolean): Token.Person? {
        val code = id.lowercase()
        val pubkey = when {
            code.startsWith("npub1") -> HavenBridge.decodeNpub(code)
            code.startsWith("nprofile1") -> HavenBridge.decodeNprofilePubkey(code)
            else -> null
        } ?: return null
        return Token.Person(code, pubkey, shared)
    }

    private val AUDIO = setOf("mp3", "m4a", "ogg", "wav", "flac")

    /** Whether a web link is to an audio file, by the end of its path. */
    private fun isAudio(url: String): Boolean {
        if (DMFile.isFileLink(url)) return DMFile.label(url) == "Audio"
        val path = url.substringAfter("://").substringBefore('?').substringBefore('#').substringAfter('/', "")
        return path.substringAfterLast('/').substringAfterLast('.', "").lowercase() in AUDIO
    }

    /** The post in this app's own share link, `https://nostrvault.app/thread/<nevent, note, naddr or id>`. */
    private fun threadCode(url: String): MessageRef? {
        val rest = url.substringAfter("://")
        val host = rest.substringBefore('/').lowercase()
        if (host != ProfileWebLink.HOST && host != "www.${ProfileWebLink.HOST}") return null
        val segments = rest.substringAfter('/', "").substringBefore('?').substringBefore('#').split('/').filter { it.isNotEmpty() }
        if (segments.size != 2 || !segments[0].equals("thread", ignoreCase = true)) return null
        val id = segments[1].lowercase()
        if (QuoteRef.key(id) is QuoteRef.Key.Event) return MessageRef(id, id, null, null)
        return ref(id)
    }

    /** A link without the punctuation that ends the sentence, or a bracket it didn't open. */
    private fun trimLink(link: String): String {
        var end = link.length
        // Closing brackets without their opening one, counted once.
        var round = link.count { it == ')' } - link.count { it == '(' }
        var square = link.count { it == ']' } - link.count { it == '[' }
        while (end > 0) {
            when (link[end - 1]) {
                in ".,;:!?'" -> Unit
                ')' -> if (round-- <= 0) break
                ']' -> if (square-- <= 0) break
                else -> break
            }
            end--
        }
        return link.substring(0, end)
    }

    /**
     * [text] as its bubble draws it. Each post linked with `nostr:`, audio file, invoice or token
     * becomes a card or row under the words, once, and its code leaves the
     * text with a full stop or comma right after it. Past [MAX_CARDS] it stays
     * in the words, as its label or link.
     */
    fun parse(text: String): Parsed {
        val all = tokens(text)
        if (all.none { itemKey(it) != null }) return Parsed(all, emptyList())
        val items = LinkedHashMap<String, Token>()
        val words = mutableListOf<Token>()
        var cut = false
        for (token in all) {
            val key = itemKey(token)
            if (key != null && (key in items || items.size < MAX_CARDS)) {
                items.getOrPut(key) { token }
                cut = true
                continue
            }
            if (cut && token is Token.Text) closeGap(words, token.text) else words += token
            cut = false
        }
        // The space left at either end.
        (words.firstOrNull() as? Token.Text)?.let { words[0] = Token.Text(it.text.trimStart()) }
        (words.lastOrNull() as? Token.Text)?.let { words[words.lastIndex] = Token.Text(it.text.trimEnd()) }
        return Parsed(words.filterNot { it is Token.Text && it.text.isEmpty() }, items.values.toList())
    }

    /** Joins the words after a card's code to those before it, leaving no hole: no double space and no empty line. */
    private fun closeGap(words: MutableList<Token>, after: String) {
        val rest = after.trimStart('.', ',').trimStart(' ', '\t')
        val last = words.lastOrNull()
        if (last !is Token.Text) {
            words += Token.Text(if (last == null || rest.startsWith("\n") || rest.isEmpty()) rest else " $rest")
            return
        }
        val before = last.text.trimEnd(' ', '\t')
        val joined = when {
            rest.isEmpty() || before.isEmpty() -> before + rest
            before.endsWith("\n") -> before + rest.removePrefix("\n")
            rest.startsWith("\n") -> before + rest
            else -> "$before $rest"
        }
        words[words.lastIndex] = Token.Text(joined)
    }

    private val REPLY_CODE = Regex("""^\s*(?:nostr:)?((?:note|nevent)1[a-z0-9]+)\s+""", RegexOption.IGNORE_CASE)

    /**
     * A reply from another app may start with the code of the message it
     * answers, which the quote above it already shows: [text] without it.
     * Unchanged when it answers nothing ([parentId] null), the code names
     * something else, or there are no words after it.
     */
    fun withoutReplyCode(text: String, parentId: String?): String {
        if (parentId == null) return text
        val match = REPLY_CODE.find(text) ?: return text
        if (!ref(match.groupValues[1])?.key.equals(parentId, ignoreCase = true)) return text
        return text.substring(match.range.last + 1).ifBlank { text }
    }
}
