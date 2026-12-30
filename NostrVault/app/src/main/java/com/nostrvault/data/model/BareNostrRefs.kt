package com.nostrvault.data.model

import com.nostrvault.data.model.groups.GroupPostLinks
import com.nostrvault.relay.HavenBridge
import com.nostrvault.util.findAllOnce

/**
 * NIP-19 references written without `nostr:` — `nevent1…`, `@npub1…` — and
 * what a reference opens. Port of iOS `QuoteReference.prefixBare` /
 * `target(ofBech32:)` (#1250).
 *
 * A bare person reads as a mention: [prefixBarePeople] gives it the prefix so
 * every parser that already handles `nostr:` treats it the same. A bare post is
 * a link, never a frame, and nothing is fetched to draw it: only `nostr:` asks
 * for the frame (Logen 2026-12-30). [posts] finds those, [label] names them.
 */
object BareNostrRefs {

    /** What a reference opens. */
    sealed class Target {
        data class Note(val id: String) : Target()
        /** [naddr] is the lowercased bech32, for the address route. */
        data class Address(val naddr: String, val coordinate: QuoteRef.Coordinate) : Target()
        data class Profile(val pubkey: String) : Target()
    }

    /**
     * A reference not part of a URL or a longer word; a leading `@` is taken
     * with it. The bech32 alphabet has no b, i, o or 1 after the separator.
     */
    private val BARE = Regex(
        """(?<![A-Za-z0-9_/:.=?&#%+~@-])@?((?:npub|nprofile|note|nevent|naddr)1[02-9ac-hj-np-z]+)(?![A-Za-z0-9])""",
    )

    /**
     * [content] with `nostr:` put in front of every bare npub or nprofile that
     * decodes. Only references that decode (checksum included) are touched,
     * so a word that merely starts like one ("note1st") stays text, and one
     * inside a URL (`njump.me/nevent1…`) stays part of the URL. A leading `@`
     * is dropped: the mention draws its own.
     */
    fun prefixBarePeople(content: String): String = prefixed(content) { it is Target.Profile }

    /** The same for a bare note, nevent or naddr: what a post being written names ([QuoteRef.writtenIdentifiers]). */
    fun prefixBarePosts(content: String): String = prefixed(content) { it != null && it !is Target.Profile }

    private fun prefixed(content: String, wanted: (Target?) -> Boolean): String {
        if (!content.contains('1')) return content
        return BARE.replace(content) { m ->
            val bech = m.groupValues[1]
            if (wanted(target(bech))) "nostr:$bech" else m.value
        }
    }

    /** A post named by its code alone; [range] is where it stands, a leading `@` included. */
    data class Post(val range: IntRange, val code: String) {
        /** What a tap opens, in the app ([opensInApp]). */
        val link: String get() = "nostr:$code"
        val label: String get() = label(code)
    }

    /** Every bare note, nevent and naddr in [content] a tap can open, in order. */
    fun posts(content: String): List<Post> {
        if (!content.contains("note1") && !content.contains("nevent1") && !content.contains("naddr1")) return emptyList()
        return BARE.findAllOnce(content).mapNotNull { m ->
            m.groupValues[1].takeIf(::opens)?.let { Post(m.range, it) }
        }.toList()
    }

    /** Whether [code] is a post the app has a screen for. */
    fun opens(code: String): Boolean = when (val target = target(code)) {
        is Target.Note -> true
        is Target.Address -> QuoteRef.isLinkableKind(target.coordinate.kind)
        else -> false
    }

    /** A `nostr:` link to a post, which this app opens itself. */
    fun opensInApp(link: String): Boolean =
        link.startsWith("nostr:", ignoreCase = true) && opens(link.substring("nostr:".length))

    /** "nevent1qq…x4f2"; a group's address says which group. Read from the code alone. */
    fun label(code: String): String =
        GroupPostLinks.invite("nostr:$code")?.let(GroupPostLinks::label)
            ?: (code.take(code.indexOf('1') + 3) + "…" + code.takeLast(4))

    /** [code] as a markdown link with its [label]. */
    private fun markdownLink(code: String) = "[${label(code).replace("[", "").replace("]", "")}](nostr:$code)"

    /**
     * An article's [markdown] with its bare posts made links. Code stays code, a
     * link's own label stays as written, and `[words](nevent1…)` keeps its words.
     */
    fun markdownLinks(markdown: String): String {
        if (posts(markdown).isEmpty()) return markdown
        var fence: String? = null
        return markdown.lines().joinToString("\n") { line ->
            val head = line.trimStart()
            val open = fence
            if (open != null) {
                if (head.startsWith(open)) fence = null
                return@joinToString line
            }
            fence = listOf("```", "~~~").firstOrNull(head::startsWith)
            if (fence != null) line else linkedLine(line)
        }
    }

    private fun linkedLine(line: String): String {
        val out = StringBuilder()
        var at = 0
        for (post in posts(line)) {
            val start = post.range.first
            val end = post.range.last + 1
            out.append(line, at, start)
            out.append(
                when {
                    line.startsWith("](", start - 2) -> post.link
                    // Inside `code`, or in the words of a link that goes somewhere else.
                    line.substring(0, start).count { it == '`' } % 2 == 1 || inLinkLabel(line, start, end) -> line.substring(start, end)
                    else -> markdownLink(post.code)
                },
            )
            at = end
        }
        return out.append(line, at, line.length).toString()
    }

    private fun inLinkLabel(line: String, start: Int, end: Int): Boolean {
        val open = line.lastIndexOf('[', start)
        if (open < 0 || line.indexOf(']', open) in 0 until start) return false
        val close = line.indexOf(']', end)
        return close >= 0 && line.startsWith("](", close)
    }

    /**
     * What a bare bech32 reference opens, or null when it does not decode to
     * one. `nsec1` and other kinds are never a target. HavenBridge's decoder
     * checks the checksum, so a mistyped paste never opens some other note.
     */
    fun target(identifier: String): Target? {
        val id = identifier.lowercase()
        return when {
            id.startsWith("note1") -> HavenBridge.decodeNote(id)?.let { Target.Note(it) }
            id.startsWith("nevent1") -> HavenBridge.decodeNevent(id)?.let { Target.Note(it) }
            id.startsWith("naddr1") -> HavenBridge.decodeNaddr(id)?.let { Target.Address(id, it) }
            id.startsWith("npub1") -> HavenBridge.decodeNpub(id)?.let { Target.Profile(it) }
            id.startsWith("nprofile1") -> HavenBridge.decodeNprofilePubkey(id)?.let { Target.Profile(it) }
            else -> null
        }
    }

    /**
     * What a search-field paste opens: a `nostr:` link or the same reference
     * bare, with an optional leading `@`. Null for anything else, which then
     * searches as text.
     */
    fun pastedTarget(query: String): Target? {
        var body = query.trim()
        if (body.startsWith("@")) body = body.drop(1)
        if (body.startsWith("nostr:", ignoreCase = true)) body = body.drop("nostr:".length)
        if (body.isEmpty() || !body.all { it.isLetterOrDigit() && it.code < 128 }) return null
        return target(body)
    }
}
