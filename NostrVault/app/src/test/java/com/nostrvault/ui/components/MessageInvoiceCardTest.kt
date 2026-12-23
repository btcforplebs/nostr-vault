package com.nostrvault.ui.components

import com.nostrvault.service.PayState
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
    private val states = listOf(PayState.Idle, PayState.Paying, PayState.Paid, PayState.Failed("no route"), PayState.Unclear(true), PayState.Unclear(false))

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
        val paid = card(PayState.Paid, now = 4_600)
        assertEquals("paid before it expired", listOf("Paid", "Paid"), listOf(paid.status, paid.pay))
        assertFalse(paid.payEnabled || paid.expired)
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

    /** The wallet hasn't said how it went, so it may have paid: Pay isn't offered, expired or not. */
    @Test fun anUnclearPaymentIsNotOfferedAgain() {
        for (now in listOf(1_000L, 4_600L)) {
            val looking = card(PayState.Unclear(looking = true), now)
            assertEquals("Checking…", looking.pay)
            assertEquals("Still checking. Look in your wallet's history first.", looking.note)
            val done = card(PayState.Unclear(looking = false), now)
            assertEquals("Not confirmed", done.pay)
            assertEquals("Not confirmed by your wallet. Check its history.", done.note)
            for (card in listOf(looking, done)) {
                assertFalse(card.payEnabled)
                assertFalse(card.failed)
            }
        }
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

    /** One way to pay in the whole message drawing: the feed card's, behind its question, handed to [com.nostrvault.service.InvoicePayments]. */
    @Test fun onlyTheFeedCardPays() {
        val main = File("src/main/java/com/nostrvault")
        val folder = File(main, "ui/components")
        val pays = Regex("""payInvoice|invoicePayments\(\)\.pay\(""")
        val paying = folder.listFiles()!!.filter { it.name.startsWith("Message") && pays.containsMatchIn(it.readText()) }
        assertEquals(emptyList<File>(), paying)
        val card = File(folder, "LightningInvoiceCard.kt").readText()
        assertFalse("the card never asks the wallet itself", "payInvoice" in card)
        assertEquals(1, Regex("""\.pay\(""").findAll(card).count())
        assertTrue(card.indexOf("if (confirming && canPay)") in 0 until card.indexOf(".pay("))
        assertEquals("one payment call", 1, Regex("""\.payInvoice\(""").findAll(File(main, "service/InvoicePayments.kt").readText()).count())
    }

    /** A card that is drawn again reads how its payment went; it keeps nothing of it itself. */
    @Test fun theCardKeepsNoPaymentOfItsOwn() {
        val card = File("src/main/java/com/nostrvault/ui/components/LightningInvoiceCard.kt").readText()
        assertNull(Regex("""rememberCoroutineScope|mutableStateOf<PayState>|\.launch""").find(card)?.value)
        assertTrue("invoicePayments().states.collectAsState()" in card)
    }
}
