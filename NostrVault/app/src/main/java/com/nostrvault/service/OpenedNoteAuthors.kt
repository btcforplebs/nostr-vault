package com.nostrvault.service

import com.nostrvault.data.model.QuoteRef
import com.nostrvault.relay.HavenBridge
import java.util.concurrent.ConcurrentHashMap

/**
 * Who wrote a note opened by its `nevent1…` (a search paste, a `nostr:` link),
 * by id. The note screen is opened by bare hex id, so without this the miss
 * lookup never knew the author and never asked their write relays: Logen
 * 97b6186e (2026-11-29), Kitty_Kawasaki's note sat only on relay.bnos.space
 * and soloco.nl, not on its poster.place hint, primal or btcforplebs.
 * iOS twin: `FeedService.rememberNevent` (FeedService+NoteFetching.swift).
 */
object OpenedNoteAuthors {
    private const val MAX = 500
    private val authors = ConcurrentHashMap<String, String>()

    /** Keeps the author [identifier] (an nevent, with or without `nostr:`) names. */
    fun rememberNevent(identifier: String, decode: (String) -> QuoteRef.EventPointer? = HavenBridge::decodeNeventPointer) {
        val bech = identifier.trim().removePrefix("nostr:").substringBefore('?').lowercase()
        if (!bech.startsWith("nevent1")) return
        val pointer = decode(bech) ?: return
        val author = pointer.author ?: return
        if (authors.size >= MAX) authors.clear()
        authors[pointer.id] = author
    }

    fun authorOf(id: String): String? = authors[id]

    internal fun clear() = authors.clear()
}

/**
 * The entries of someone else's relay list worth dialling: wss:// on a public
 * host. Loopback, 127.x, LAN, .local and plain ws:// are dropped (Kitty's list
 * has `ws://localhost:4869` as a write relay). Only read from, never added to
 * the user's own list.
 */
fun publicRelays(urls: List<String>?): List<String> =
    urls.orEmpty().mapNotNull(NoteReferenceHints::reachableHint).filter { it.lowercase().startsWith("wss://") }
