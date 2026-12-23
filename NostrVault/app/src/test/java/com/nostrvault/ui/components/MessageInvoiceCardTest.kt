package com.nostrvault.ui.components

import com.nostrvault.util.Bolt11Amount
import com.nostrvault.util.Bolt11Details
import com.nostrvault.util.NoteInvoices
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** What an invoice's card in a chat bubble says, and when it can be paid. */
class MessageInvoiceCardTest {
    private val match = NoteInvoices.Match("lnbc", "lnbc", Bolt11Details(Bolt11Amount.Sats(2_100), "Coffee", 1_000, 4_600))
    private val states = listOf(PayState.Idle, PayState.Paying, PayState.Paid, PayState.Failed("no route"))

    private fun card(state: PayState = PayState.Idle, now: Long = 1_000, wallet: Boolean = true, canPay: Boolean = true) =
        messageInvoice(match, state, now, wallet, canPay, copied = false)

    @Test fun oneThatCanBePaid() {
        val card = card()
        assertEquals("${java.text.NumberFormat.getIntegerInstance().format(2_100)} sats", card.amount)
        assertEquals("Expires in 1 hr", card.status)
        assertEquals("Coffee", card.memo)
        assertEquals("Pay", card.pay)
        assertTrue(card.payEnabled)
    }

    @Test fun anExpiredOneHasNoPayButton() {
        for (state in listOf(PayState.Idle, PayState.Failed("no route"))) {
            val card = card(state, now = 4_600)
            assertEquals("Expired", card.status)
            assertNull(card.pay)
            assertFalse(card.payEnabled)
        }
        assertEquals("paid before it expired", "Paid", card(PayState.Paid, now = 4_600).status)
    }

    @Test fun aRequestShowsTheAmountAndCopyOnly() {
        for (state in states) for (now in listOf(1_000L, 4_600L)) for (wallet in listOf(true, false)) {
            val card = card(state, now, wallet, canPay = false)
            assertNull(card.pay)
            assertFalse(card.payEnabled)
            assertNull(card.memo)
            assertNull(card.note)
        }
        assertEquals("", card(canPay = false).status)
    }

    @Test fun itIsPaidOnceAndOnlyWithAWallet() {
        assertFalse(card(wallet = false).payEnabled)
        assertFalse(card(PayState.Paying).payEnabled)
        assertFalse(card(PayState.Paid).payEnabled)
        assertTrue("a failed payment can be tried again", card(PayState.Failed("no route")).payEnabled)
    }

    /** The chat bubble is what knows about requests: it alone says whether a message may be paid from. */
    @Test fun aRequestsBubbleAllowsNoPayment() {
        val main = File("src/main/java/com/nostrvault")
        val allowed = Regex("""canPay = ([^,)\n]+)""")
        fun values(file: String) = allowed.findAll(File(main, file).readText()).map { it.groupValues[1].trim() }.toList()
        assertEquals(listOf("!holdMedia"), values("ui/screens/dm/DMMessageBubble.kt"))
        assertTrue("held unless told otherwise", "holdMedia: Boolean = true," in File(main, "ui/screens/dm/DMMessageBubble.kt").readText())
        assertTrue("no payment unless told otherwise", "canPay: Boolean = false," in File(main, "ui/components/MessageMentionText.kt").readText())
        assertEquals("handed on as it is", listOf("canPay"), values("ui/components/MessageMentionText.kt"))
    }

    /** One payment in the whole message drawing: the feed card's, behind its question. */
    @Test fun onlyTheFeedCardPays() {
        val folder = File("src/main/java/com/nostrvault/ui/components")
        val paying = folder.listFiles()!!.filter { it.name.startsWith("Message") && "payInvoice" in it.readText() }
        assertEquals(emptyList<File>(), paying)
        val card = File(folder, "LightningInvoiceCard.kt").readText()
        assertEquals(1, Regex("""\.payInvoice\(""").findAll(card).count())
        assertTrue(card.indexOf("if (confirming && canPay)") in 0 until card.indexOf(".payInvoice("))
    }
}
