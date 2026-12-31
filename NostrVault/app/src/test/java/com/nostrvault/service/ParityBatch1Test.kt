package com.nostrvault.service

import com.nostrvault.data.model.SearchTermMatcher
import com.nostrvault.data.model.SearchWireMessage
import com.nostrvault.data.model.VaultActivity
import com.nostrvault.relay.HavenConfig
import com.nostrvault.util.RelativeTime
import java.time.ZoneOffset
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Android twins of Apple fixes, parity doc 2026-12-17 gaps 1, 2, 4 and 5. */
class ParityBatch1Test {

    // ── Gap 1: a wallet error that may still settle (iOS #3237) ──

    @Test fun walletErrorsThatMayHaveTriedToPayCountAsMayStillPay() {
        for (code in listOf("PAYMENT_FAILED", "INTERNAL", "OTHER", "SOMETHING_NEW")) {
            assertTrue(code, NWCService.mayStillSettle(NWCWalletException(code, "x")))
        }
        for (code in listOf("INSUFFICIENT_BALANCE", "QUOTA_EXCEEDED", "RATE_LIMITED", "RESTRICTED", "UNAUTHORIZED", "NOT_IMPLEMENTED")) {
            assertFalse(code, NWCService.mayStillSettle(NWCWalletException(code, "x")))
        }
        assertFalse(NWCService.mayStillSettle(IllegalStateException("bad invoice")))
    }

    @Test fun aZapWithAWalletErrorIsNotOfferedAgain() {
        assertEquals(
            ZapSendService.Payment.Unconfirmed(walletSilent = false, walletSaid = "boom"),
            ZapSendService.paymentAfterError(NWCWalletException("INTERNAL", "boom")),
        )
        assertTrue(ZapSendService.paymentAfterError(NWCWalletException("INSUFFICIENT_BALANCE", "low")) is ZapSendService.Payment.Failed)
        assertTrue(ZapSendService.paymentAfterError(NWCNotSentException("offline")) is ZapSendService.Payment.Failed)
    }

    // ── Gap 4: a repost's e hint is never this phone's own relay (iOS #2642) ──

    @Test fun repostHintSkipsLoopbackAndLanFeedRelays() {
        val config = HavenConfig(
            ownerNpub = "npub1x",
            feedRelays = listOf("ws://127.0.0.1:3355", "wss://box.local", "wss://relay.damus.io"),
            blastrRelays = listOf("wss://nos.lol"),
        )
        assertEquals("wss://relay.damus.io", repostRelayHint(null, config))
        assertEquals("wss://author.example", repostRelayHint("wss://author.example", config))
    }

    @Test fun repostHintFallsBackToAPublicWriteRelayNotLoopback() {
        val config = HavenConfig(
            ownerNpub = "npub1x",
            feedRelays = listOf("ws://127.0.0.1:3355"),
            inboxRelays = listOf("ws://127.0.0.1:3355"),
            blastrRelays = listOf("ws://192.168.1.4:3355", "wss://nos.lol"),
        )
        assertEquals("wss://nos.lol", repostRelayHint(null, config))
    }

    // ── Gap 5: search notes are signature-checked (iOS #3233) ──

    private fun noteEvent(id: String, raw: String) = SearchWireMessage.Event(
        subId = "s", id = id, pubkey = "b".repeat(64), kind = 1,
        content = "sunset at the pier", createdAt = 1_700_000_000L, tags = emptyList(), raw = raw,
    )

    @Test fun aForgedSearchNoteIsDropped() {
        val session = GlobalSearchSession(
            query = "sunset",
            matcher = SearchTermMatcher.create("sunset")!!,
            plan = GlobalSearchSession.Plan(null, null, emptyList()),
            own = emptySet(),
            follows = emptySet(),
            verifyEvent = { raw -> raw == "signed" },
        )
        session.accept("svc", noteEvent("1".repeat(64), raw = "signed"), verify = true)
        session.accept("svc", noteEvent("2".repeat(64), raw = "forged"), verify = true)
        session.accept("phone", noteEvent("3".repeat(64), raw = "forged"), verify = false)
        assertEquals(listOf("1".repeat(64)), session.publish(running = false).notes.map { it.id })
    }

    // ── Gap 2: extreme created_at never throws ──

    @Test fun relativeTimesSurviveExtremeDates() {
        val now = 1_797_500_000L
        for (at in listOf(Long.MIN_VALUE, -9_000_000_000_000_000_000L, Long.MAX_VALUE)) {
            RelativeTime.abbreviated(at, now, ZoneOffset.UTC)
            RelativeTime.numeric(at, now, ZoneOffset.UTC)
        }
        assertEquals("5m ago", RelativeTime.abbreviated(now - 300, now, ZoneOffset.UTC))
    }

    @Test fun vaultDropsEventsAndFollowsDatedBeforeZero() {
        val me = "a".repeat(64)
        val now = 1_797_500_000L
        val ann = "b".repeat(64)
        val bob = "c".repeat(64)
        val events = listOf(
            VaultActivity.Event("1".repeat(64), ann, 1, Long.MIN_VALUE, "hi", listOf(listOf("p", me))),
            VaultActivity.Event("2".repeat(64), bob, 1, now - 60, "hello", listOf(listOf("p", me))),
        )
        val follows = listOf(
            VaultActivity.Follow(ann, -9_000_000_000_000_000_000L),
            VaultActivity.Follow(bob, now - 120),
        )
        val list = VaultActivity.build(events, me, setOf(1), follows, zone = ZoneOffset.UTC, now = now)
        val day = java.time.Instant.ofEpochSecond(now - 120).atZone(ZoneOffset.UTC).toLocalDate()
        assertEquals(listOf("2".repeat(64), "follow-$day"), list.map { it.id })
        assertTrue(list.none { ann in it.actors })
    }
}
