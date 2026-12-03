package com.nostrvault.data.model

/**
 * Who reaches the Messages inbox. A gift-wrapped DM is signed by a throwaway
 * key, so the relay stores every wrap tagged to you whoever sent it; only the
 * opened message names the person, and this check runs on that real sender.
 *
 * A conversation is in the inbox when you have written to them, or when the
 * other person is within your chosen number of hops ([trustedWithin], the
 * Message requests setting, 1-5, default 2). Following you is not trust:
 * anyone can follow anyone. Everyone else waits under Requests, unread but
 * silent, and answering moves the conversation into the inbox. The same rule
 * on every platform (RESEARCH/NV_MESSAGES_TAB_SURVEY.md, step 3).
 *
 * Fails closed: with no trust graph yet, only conversations you took part in
 * reach the inbox. iOS: DMTrust.swift.
 */
object DMTrust {
    /** The Message requests setting's range: hop 1 is the people you follow. */
    val HOPS = 1..5
    const val DEFAULT_HOPS = 2

    /**
     * The hops [hops] really reaches: 3-5 need the desktop Vault's rank file
     * ([hasRank]); without one they act as 2.
     */
    fun hopsInUse(hops: Int, hasRank: Boolean): Int {
        val n = hops.coerceIn(HOPS)
        return if (n > 2 && !hasRank) 2 else n
    }

    /**
     * Everyone within [hops] of you: 1 = [follows]; 2 = the relay's [web]
     * (your follows and the people they follow); 3-5 = also the people the
     * desktop Vault's [rank] put at that ring or nearer. With no rank file,
     * 3-5 are 2.
     */
    fun trustedWithin(hops: Int, follows: Set<String>, web: Set<String>, rank: TrustRankCopy?): Set<String> {
        val n = hopsInUse(hops, rank != null)
        if (n == 1) return follows
        val near = web + follows
        if (n == 2 || rank == null) return near
        val out = HashSet<String>(near)
        for ((pubkey, person) in rank.people) if (person.hop in 1..n) out += pubkey
        return out
    }

    /** A room ([DMRoom]) is in the inbox when any member of it is someone you trust. */
    fun isInbox(counterparty: String, youWrote: Boolean, trusted: Set<String>, own: Set<String>): Boolean {
        if (youWrote) return true
        return DMRoom.members(counterparty).any { member ->
            val key = member.lowercase()
            own.any { it.lowercase() == key } || key in trusted || member in trusted
        }
    }

    data class Split<C>(val inbox: List<C>, val requests: List<C>)

    /** Splits conversations into the inbox and Requests, keeping their order. */
    fun <C> split(
        conversations: List<C>,
        trusted: Set<String>,
        own: Set<String>,
        counterparty: (C) -> String,
        youWrote: (C) -> Boolean,
    ): Split<C> {
        val inbox = mutableListOf<C>()
        val requests = mutableListOf<C>()
        for (c in conversations) {
            if (isInbox(counterparty(c), youWrote(c), trusted, own)) inbox.add(c) else requests.add(c)
        }
        return Split(inbox, requests)
    }
}
