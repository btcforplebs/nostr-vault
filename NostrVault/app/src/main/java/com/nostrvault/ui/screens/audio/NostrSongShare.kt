package com.nostrvault.ui.screens.audio

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import com.nostrvault.data.model.QuoteRef
import com.nostrvault.relay.HavenBridge
import com.nostrvault.relay.HavenQuoteDecoder
import com.nostrvault.service.audio.NostrTrack
import com.nostrvault.ui.components.threadLink

/**
 * Sharing a Nostr song (kind 36787 / 31337, Music tab check 2026-12-07 fix 4): its `naddr`, which names the
 * addressable event itself so it keeps pointing at the song across edits; a note about it; or the nostrvault.app page
 * to another app. Twin of [com.nostrvault.ui.screens.live.LiveStreamShare]. iOS: NostrSongShare.
 */
object NostrSongShare {
    /** The song's `naddr` from its address `<kind>:<pubkey>:<d>`. Null when it isn't a song's or can't be encoded. */
    fun naddr(address: String): String? {
        val parts = address.split(":", limit = 3)
        val kind = parts.getOrNull(0)?.toIntOrNull()?.takeIf { it in NostrTrack.KINDS } ?: return null
        val pubkey = parts.getOrNull(1)?.takeIf { it.length == 64 } ?: return null
        val d = parts.getOrNull(2)?.takeIf { it.isNotEmpty() } ?: return null
        return HavenBridge.encodeNaddr(d, pubkey, kind)
    }

    /**
     * What "Post about this" starts the composer with: "<title> by <artist>" and the song's `nostr:naddr1…`. The naddr
     * draws the playable song card (art, title, artist), so nothing else is added.
     */
    fun noteText(title: String, artist: String?, naddr: String?): String {
        val name = title.trim().ifEmpty { "A song" }
        val by = artist?.trim()?.takeIf { it.isNotEmpty() }?.let { " by $it" } ?: ""
        return if (naddr != null) "$name$by\n\nnostr:$naddr" else "$name$by"
    }


    /**
     * NIP-18 `q` tags (and the author's `p`) for the songs a note's text quotes: one `["q", "<kind>:<pubkey>:<d>", ""]`
     * per `nostr:naddr1…` naming a 36787 or 31337, once each. No relay hint, as for any quote this app posts.
     */
    fun quoteTags(content: String, decoder: QuoteRef.Decoder = HavenQuoteDecoder): List<List<String>> =
        QuoteRef.writtenIdentifiers(content)
            .filter { it.startsWith("naddr1", ignoreCase = true) }
            .mapNotNull { decoder.naddrToCoordinate(it) }
            .filter { it.kind in NostrTrack.KINDS }
            .flatMap { listOf(listOf("q", "${it.kind}:${it.pubkey}:${it.dTag}", ""), listOf("p", it.pubkey)) }
            .distinct()

    /** Copies `nostr:naddr1…`. @return false when there is none. */
    fun copyNaddr(context: Context, address: String): Boolean {
        val naddr = naddr(address) ?: return false
        val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        clipboard.setPrimaryClip(ClipData.newPlainText("Song", "nostr:$naddr"))
        return true
    }

    /** Copies the song's nostrvault.app page. @return false when there is none. */
    fun copyLink(context: Context, address: String): Boolean {
        val link = naddr(address)?.let(::threadLink) ?: return false
        val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        clipboard.setPrimaryClip(ClipData.newPlainText("Song", link))
        return true
    }

    /** Hands the song's nostrvault.app page to the system share sheet. */
    fun share(context: Context, address: String, title: String, artist: String?) {
        val link = naddr(address)?.let(::threadLink) ?: return
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_TEXT, "${noteText(title, artist, null)}\n$link")
        }
        context.startActivity(Intent.createChooser(intent, "Share song"))
    }
}
