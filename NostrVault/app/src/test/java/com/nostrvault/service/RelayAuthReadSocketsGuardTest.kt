package com.nostrvault.service

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * The read sockets that must answer a paid relay's NIP-42 AUTH
 * (RESEARCH/NV_NIP42_AUTH_REQUIRED_2026_12_07.md, Android Q1): nostr.land
 * and aggr.nostr.land refuse reads with `CLOSED "auth-required:"` until the
 * app signs in, and a socket made without `answersAuth = true` takes that
 * as the end. Signing stays limited to your own relays and an in-app key
 * ([RelayAuthResponder.signsAutomatically]); a look-up relay is never signed in to.
 *
 * Left out on purpose: the DM read pass and the Vault/Stats sockets (their
 * own sign-in), NWC (the wallet's relay, signed by the wallet key), Vertex
 * (a look-up service), the local relay and GlobalSearchSession (raw OkHttp,
 * search relays are look-up relays).
 */
class RelayAuthReadSocketsGuardTest {
    private val signsIn = listOf(
        "ui/screens/hashtag/HashtagNotesViewModel.kt" to 3,
        "ui/screens/feed/HashtagsFeed.kt" to 1,
        // The Relays feed reads only the picked relays, which may be paid ones.
        "ui/screens/feed/relays/RelaysFeedViewModel.kt" to 1,
        "service/ReelsFeedService.kt" to 1,
        "service/FeedServiceExtendedNetwork.kt" to 1,
        "service/nostr/NostrServiceEventQueries.kt" to 1,
        "service/nostr/NostrServiceProfiles.kt" to 1,
        "service/EventInspector.kt" to 1,
        "service/MarketplaceFeedService.kt" to 1,
        "service/SellerListingsLoader.kt" to 1,
        "service/LiveFeedService.kt" to 1,
        "service/LiveChatService.kt" to 1,
        "service/emoji/EmojiSetBrowser.kt" to 1,
        // Thread replies/parents and profile lookups; :299 is Vertex, left out.
        "service/nostr/NostrServiceLookups.kt" to 2,
        // The live DM socket (kinds 1059/4); :86 and :182 are the DM read pass (DMReadAuth).
        "service/dm/DMServiceExternalFetch.kt" to 1,
    )

    /** Each `WebSocketClient(...)` call in [text], arguments included. */
    private fun constructorCalls(text: String): List<String> {
        val out = mutableListOf<String>()
        var from = 0
        while (true) {
            val at = text.indexOf("WebSocketClient(", from)
            if (at < 0) return out
            var depth = 0
            var i = at + "WebSocketClient".length
            while (i < text.length) {
                if (text[i] == '(') depth++
                if (text[i] == ')' && --depth == 0) break
                i++
            }
            out += text.substring(at, i + 1)
            from = i + 1
        }
    }

    @Test
    fun `secondary read sockets and the live DM socket answer AUTH`() {
        val root = File("src/main/java/com/nostrvault")
        assertTrue("source root not found from ${File(".").absolutePath}", root.isDirectory)
        for ((path, count) in signsIn) {
            val calls = constructorCalls(File(root, path).readText())
            val signing = calls.count { it.contains("answersAuth = true") }
            assertEquals("$path: WebSocketClient calls with answersAuth = true\n${calls.joinToString("\n")}", count, signing)
        }
    }
}
