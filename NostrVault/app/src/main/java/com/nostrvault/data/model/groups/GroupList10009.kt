package com.nostrvault.data.model.groups

/**
 * The account's kind 10009 (NIP-51 "simple groups"): the groups it is in, as
 * `["group", <id>, <relay>, <name>?]` tags. It is the source of truth for the
 * Groups section, so a group joined in another client shows up in NV with no
 * action. Apple twin: Models/Groups/GroupList10009.swift.
 */
object GroupList10009 {
    /** One `group` entry: where the group is, and the name the list gave it. */
    data class Entry(val ref: GroupRef, val name: String?)

    /**
     * The newest of several copies of the list, by NIP-01's rule for
     * replaceable events: later `created_at` wins, and on a tie the lower id.
     * Copies by another author or of another kind are ignored.
     */
    fun newest(events: List<GroupWireEvent>, author: String): GroupWireEvent? {
        val me = author.lowercase()
        return events
            .filter { it.kind == GroupKinds.SIMPLE_GROUPS_LIST && it.pubkey == me }
            .minWithOrNull(compareByDescending<GroupWireEvent> { it.createdAt }.thenBy { it.id })
    }

    /**
     * The groups a list names, in its order. A tag that doesn't parse (a
     * `.fips` relay, a bad id, no relay) is skipped, as is a second tag for the
     * same group: one bad entry from another client must not hide the rest.
     */
    fun entries(event: GroupWireEvent, allowLoopbackWs: Boolean = false): List<Entry> =
        entries(event.tags, allowLoopbackWs)

    /** The same reading for bare tags (the app's own saved copy of the list). */
    fun entries(tags: List<List<String>>, allowLoopbackWs: Boolean = false): List<Entry> {
        val seen = HashSet<GroupRef>()
        return tags.filter { it.size >= 3 && it[0] == "group" }.mapNotNull { tag ->
            val ref = GroupRef.make(tag[2], tag[1], allowLoopbackWs).refOrNull() ?: return@mapNotNull null
            if (!seen.add(ref)) return@mapNotNull null
            Entry(ref, GroupInfo.cleanName(tag.getOrNull(3)).ifEmpty { null })
        }
    }

    /** `["group", id, relay, name?]` for each entry, in order. */
    fun tags(entries: List<Entry>): List<List<String>> =
        entries.map { e -> listOf("group", e.ref.groupId, e.ref.relayUrl) + listOfNotNull(e.name) }

    /**
     * Whether [tag] is a `group` entry for [ref]. Relays are compared after
     * normalising (so `wss://x/` and `wss://X` match), with the raw string as
     * a fallback for a relay this app refuses to open.
     */
    fun names(tag: List<String>, ref: GroupRef): Boolean {
        if (tag.size < 3 || tag[0] != "group" || tag[1] != ref.groupId) return false
        if (tag[2] == ref.relayUrl) return true
        return GroupRef.make(tag[2], tag[1], allowLoopbackWs = true).refOrNull() == ref
    }

    /**
     * [tags] with [entry] added at the end, or unchanged when it is already
     * there. Every other tag (another client's entries, `r` tags, entries this
     * app can't open) is kept as it was, in order.
     */
    fun adding(entry: Entry, tags: List<List<String>>): List<List<String>> =
        if (tags.any { names(it, entry.ref) }) tags else tags + tags(listOf(entry))

    /** [tags] without any `group` entry for [ref]; every other tag kept as it was. */
    fun removing(ref: GroupRef, tags: List<List<String>>): List<List<String>> =
        tags.filterNot { names(it, ref) }

    /**
     * The rows to show: the published list without the groups left here, then
     * groups joined here that it doesn't have yet. Joins and leaves made on
     * this device count until the published list catches up with them.
     */
    fun merged(remote: List<Entry>, joins: List<Entry>, leaves: Set<GroupRef>): List<Entry> {
        val seen = HashSet<GroupRef>()
        return (remote + joins).filter { it.ref !in leaves && seen.add(it.ref) }
    }

    /** The list's two halves: the public tags and the `group` tags kept in its encrypted content. */
    data class Halves(val tags: List<List<String>>, val privateTags: List<List<String>>)

    /**
     * [tags] and [privateTags] with this device's [joins] and [leaves] applied.
     * A group [secret] says is private or closed goes in the encrypted half and
     * never in the public tags, so the public list doesn't show who is in it;
     * one already listed publicly is moved over. Every other tag is kept. [move]
     * is off when the encrypted half couldn't be opened, so it won't be written:
     * nothing goes into it, and a secret group's public tag stays where it is.
     */
    fun edited(
        tags: List<List<String>>,
        privateTags: List<List<String>>,
        joins: List<Entry>,
        leaves: Set<GroupRef>,
        move: Boolean = true,
        secret: (GroupRef) -> Boolean,
    ): Halves {
        var pub = tags
        var priv = privateTags
        if (move) for (e in entries(tags, allowLoopbackWs = true)) if (secret(e.ref)) {
            val tag = tags.first { names(it, e.ref) }
            pub = removing(e.ref, pub)
            if (priv.none { names(it, e.ref) }) priv = priv + listOf(tag)
        }
        for (e in joins) {
            if (secret(e.ref)) {
                if (!move) continue
                pub = removing(e.ref, pub)
                priv = adding(e, priv)
            } else if (priv.none { names(it, e.ref) }) {
                pub = adding(e, pub)
            }
        }
        for (ref in leaves) {
            pub = removing(ref, pub)
            priv = removing(ref, priv)
        }
        return Halves(pub, priv)
    }

    /** True when [tags] lists a group [secret] says belongs in the encrypted half. */
    fun listsSecretPublicly(tags: List<List<String>>, secret: (GroupRef) -> Boolean): Boolean =
        entries(tags, allowLoopbackWs = true).any { secret(it.ref) }
}
