package com.nostrvault.service

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.assertEquals
import org.junit.Assert.fail
import org.junit.Test

/** A pay_invoice reply counts as paid only with a preimage (Tron, PR 834 re-check). */
class NWCServiceTest {
    private val json = Json { ignoreUnknownKeys = true }
    private fun reply(text: String) = json.decodeFromString<NWCResponse>(text)

    // A preimage and a minimal invoice carrying sha256(preimage) as its payment hash.
    private val preimage = "ab".repeat(32)
    private val invoice = fakeInvoice(sha256Hex(preimage))

    private fun sha256Hex(hex: String): String {
        val bytes = ByteArray(hex.length / 2) { hex.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
        return java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
    }

    /** lnbc1 + timestamp + one `p` field (52 words) + zeroed signature/checksum; Bolt11.paymentHash skips the checksum. */
    private fun fakeInvoice(hashHex: String): String {
        val charset = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"
        val bits = hashHex.chunked(2).joinToString("") { it.toInt(16).toString(2).padStart(8, '0') } + "0000"
        val words = bits.chunked(5).map { charset[it.toInt(2)] }.joinToString("")
        return "lnbc1" + "q".repeat(7) + "pp5" + words + "q".repeat(110)
    }

    private fun noPreimage(response: NWCResponse) {
        try {
            NWCService.paidPreimage(response, invoice); fail("should not count as paid")
        } catch (_: NWCNoPreimageException) {
            // Only "no preimage" is caught: a NWCNotSentException escapes and fails the test.
        }
    }

    @Test fun aPreimageIsPaid() {
        assertEquals(preimage, NWCService.paidPreimage(reply("""{"result_type":"pay_invoice","result":{"preimage":"$preimage"}}"""), invoice))
    }

    @Test fun aReplyWithNeitherPreimageNorErrorIsNotPaid() {
        noPreimage(reply("""{"result_type":"pay_invoice","result":{}}"""))
        noPreimage(reply("""{"result_type":"pay_invoice"}"""))
        noPreimage(reply("""{"result_type":"pay_invoice","result":{"preimage":""}}"""))
        noPreimage(reply("""{"result_type":"pay_invoice","result":{"preimage":"  "}}"""))
        noPreimage(NWCResponse(result = mapOf("preimage" to JsonNull)))
        noPreimage(NWCResponse(result = mapOf("preimage" to JsonPrimitive(1))))
    }

    @Test fun aWalletErrorKeepsItsCode() {
        try {
            NWCService.paidPreimage(reply("""{"result_type":"pay_invoice","error":{"code":"INSUFFICIENT_BALANCE","message":"low"}}"""), invoice)
            fail("should throw")
        } catch (e: NWCWalletException) {
            assertEquals("INSUFFICIENT_BALANCE", e.code)
        }
    }

    @Test fun aPreimageWinsOverAnErrorInTheSameReply() {
        assertEquals(preimage, NWCService.paidPreimage(
            reply("""{"result":{"preimage":"$preimage"},"error":{"code":"INSUFFICIENT_BALANCE","message":"x"}}"""),
            invoice,
        ))
    }

    @Test fun aPreimageThatDoesNotHashToTheInvoiceIsNotPaid() {
        noPreimage(reply("""{"result":{"preimage":"${"cd".repeat(32)}"}}"""))
        noPreimage(reply("""{"result":{"preimage":"ab12"}}"""))
        noPreimage(reply("""{"result":{"preimage":"zz${"ab".repeat(31)}"}}"""))
        // An invoice we can't read proves nothing either.
        try {
            NWCService.paidPreimage(reply("""{"result":{"preimage":"$preimage"}}"""), "lnbc1garbage")
            fail("should not count as paid")
        } catch (_: NWCNoPreimageException) {}
    }

    private val wallet = "a".repeat(64)
    private val requestId = "1".repeat(64)

    private fun event(
        kind: Int = 23195,
        pubkey: String = wallet,
        eTag: String? = requestId,
    ): JsonObject = buildJsonObject {
        put("id", "f".repeat(64))
        put("kind", kind)
        put("pubkey", pubkey)
        put("content", "x")
        put("tags", buildJsonArray {
            add(buildJsonArray { add(JsonPrimitive("p")); add(JsonPrimitive("b".repeat(64))) })
            if (eTag != null) add(buildJsonArray { add(JsonPrimitive("e")); add(JsonPrimitive(eTag)) })
        })
        put("sig", "0".repeat(128))
    }

    @Test fun onlyTheWalletsSignedReplyToOurRequestIsAccepted() {
        val ok: (String) -> Boolean = { true }
        assertTrue(NWCService.isWalletReply(event(), wallet, requestId, ok))
        assertTrue(NWCService.isWalletReply(event(pubkey = wallet.uppercase()), wallet, requestId, ok))
        assertFalse(NWCService.isWalletReply(event(kind = 1), wallet, requestId, ok))
        assertFalse(NWCService.isWalletReply(event(pubkey = "c".repeat(64)), wallet, requestId, ok))
        assertFalse(NWCService.isWalletReply(event(eTag = null), wallet, requestId, ok))
        assertFalse(NWCService.isWalletReply(event(eTag = "2".repeat(64)), wallet, requestId, ok))
        // Right shape, bad signature.
        assertFalse(NWCService.isWalletReply(event(), wallet, requestId) { false })
    }


    @Test fun aReplyWithoutProofKeepsSendFromPayingAgain() {
        assertTrue(NWCService.mayStillSettle(NWCTimeoutException()))
        assertTrue(NWCService.mayStillSettle(NWCNoPreimageException()))
        assertFalse(NWCService.mayStillSettle(NWCNotSentException("x")))
        assertFalse(NWCService.mayStillSettle(NWCWalletException("INSUFFICIENT_BALANCE", "low")))
        // The wallet screen's LNURL send clears its form on either (it must not leave Send one tap away).
        val screen = java.io.File("src/main/java/com/nostrvault/ui/screens/wallet/WalletViewModel.kt").readText()
        val pay = screen.substringAfter("nwcService.payInvoice(invoice)").substringBefore("onSent()")
        assertTrue(Regex("""catch \(e: NWCException\) \{\s*if \(!NWCService\.mayStillSettle\(e\)\) throw e""").containsMatchIn(pay))
    }
}
