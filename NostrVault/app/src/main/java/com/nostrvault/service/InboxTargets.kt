package com.nostrvault.service

import com.nostrvault.relay.DMInbox
import com.nostrvault.util.LocalHost

/**
 * Outbox model, reply side (NIP-65): a note that tags people also goes to
 * each tagged person's inbox (the read relays in their kind 10002), where
 * their apps look for replies and mentions. Pure, so the rules are tested
 * without sockets. The Apple twin (A-O1) mirrors these rules.
 *
 * Before this, only the first `p` tag got a copy, even when it was the
 * author, and everyone else tagged in the post was skipped.
 */
object InboxTargets {

    /** Notes, reposts, reactions, generic reposts, comments, polls and poll votes. */
    val KINDS = setOf(1, 6, 7, 16, 1111, 1068, 1018)

    /** Inbox relays per tagged person. */
    const val RELAYS_PER_PERSON = 3

    /** Tagged people per post. */
    const val MAX_PEOPLE = 12

    /** How long a send waits for an unknown inbox list before going without it. */
    const val UNKNOWN_LIST_WAIT_MS = 3_000L

    /** How long a person found with no inbox relays is not asked again. */
    const val NO_INBOX_RETRY_MS = 10 * 60_000L

    /**
     * The people [tags] name in `p` tags, without the author ([authorPubkey])
     * and duplicates, at most [MAX_PEOPLE]. Empty for a kind outside [KINDS]:
     * a follow list or mute list must never land in the inboxes of everyone
     * it names.
     *
     * When the cap cuts, the people the post is for go first: the first `p`
     * tag (the parent author on a reply, the reacted-to author on a reaction),
     * then the tagged people [mentioned] names (the `nostr:npub`/`nprofile`
     * refs typed in the content, in content order), then everyone else in tag
     * order. A reply inherits the whole thread's `p` tags ahead of the typed
     * mentions, so plain tag order dropped exactly the person the user tagged.
     */
    fun people(
        kind: Int,
        tags: List<List<String>>,
        authorPubkey: String,
        mentioned: List<String> = emptyList(),
    ): List<String> {
        if (kind !in KINDS) return emptyList()
        val tagged = LinkedHashSet<String>()
        tags.asSequence()
            .filter { it.size >= 2 && it[0] == "p" }
            .map { it[1].trim().lowercase() }
            .filter { it.length == 64 && it.all { c -> c in '0'..'9' || c in 'a'..'f' } }
            .forEach { tagged.add(it) }
        tagged.remove(authorPubkey.lowercase())
        val ranked = LinkedHashSet<String>()
        tagged.firstOrNull()?.let { ranked.add(it) }
        mentioned.asSequence().map { it.lowercase() }.filter { it in tagged }.forEach { ranked.add(it) }
        ranked.addAll(tagged)
        return ranked.take(MAX_PEOPLE)
    }

    /**
     * The relays to send to: up to [RELAYS_PER_PERSON] inbox relays of each of
     * [people], from [inboxes] (pubkey -> kind 10002 read relays), with no
     * relay twice. Blastr relays and relays that aren't on the public
     * network ([isPublicRelay]) are left out; a person
     * whose list isn't in [inboxes] gets nothing.
     */
    fun relays(people: List<String>, inboxes: Map<String, List<String>>): List<String> {
        val seen = HashSet<String>()
        val out = ArrayList<String>()
        for (person in people) {
            val list = inboxes[person] ?: continue
            list.asSequence()
                .map(DMInbox::normalizedRelayURL)
                .filter { it.isNotEmpty() && !it.contains("blastr") && isPublicRelay(it) }
                .distinctBy { it.lowercase() }
                .take(RELAYS_PER_PERSON)
                .forEach { if (seen.add(it.lowercase())) out.add(it) }
        }
        return out
    }

    /**
     * A relay someone else's list may send this device to: `wss://` on a
     * public host. Never this device, the local network (LAN, link-local,
     * `.local`, carrier NAT) or Tor, however the host is spelled: a stranger's
     * kind 10002 must not make the app post into the user's own network.
     */
    fun isPublicRelay(url: String): Boolean {
        val uri = runCatching { java.net.URI(url.trim()) }.getOrNull() ?: return false
        if (uri.scheme?.lowercase() != "wss" || uri.rawUserInfo != null) return false
        val authority = uri.rawAuthority ?: return false
        val host = (uri.host ?: if (authority.startsWith("[")) authority.substringBefore(']') + "]" else authority.substringBefore(':'))
            .let(LocalHost::normalize)
        if (host.isEmpty() || host.endsWith(".onion")) return false
        if (!host.contains('.') && !host.contains(':')) return false
        return !LocalHost.isLocal(host)
    }

    /**
     * Of [people], those with no inbox list in [inboxes] that are worth asking
     * for: a person asked before and found with none ([noInboxUntil], pubkey ->
     * time to ask again) is skipped until then, so every post that tags them
     * doesn't cost a lookup and the full wait.
     */
    fun unknown(
        people: List<String>,
        inboxes: Map<String, List<String>>,
        noInboxUntil: Map<String, Long> = emptyMap(),
        nowMs: Long = 0L,
    ): List<String> =
        people.filter { inboxes[it] == null && (noInboxUntil[it] ?: Long.MIN_VALUE) <= nowMs }
}
