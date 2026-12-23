package com.nostrvault.data.model

import org.junit.Assert.assertEquals
import org.junit.Test

/** A Lightning invoice in a message: a card under the words, and "Lightning invoice" where there is only a line. */
class MessageInvoiceTest {
    /** 2,100 sats, "Coffee for Logen" (NoteInvoicesTest). */
    private val coffee = "lnbc21u1p50l9cqpp5qqqsyqcyq5rqwzqfpg9scrgwpugpzysnzs23v9ccrydpk8qarc0sdq6gdhkven9v5sxvmmjypxx7em9dcxqrrssqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqsz8ap9"

    @Test fun aLineSaysWhatItIs() {
        assertEquals("Lightning invoice", MessageLine.of(coffee))
        assertEquals("Here: Lightning invoice thanks", MessageLine.of("Here: lightning:$coffee thanks"))
        assertEquals("Lightning invoice", MessageLine.of("LIGHTNING:${coffee.uppercase()}"))
    }

    @Test fun oneCardEachUnderTheWords() {
        for (written in listOf(coffee, "lightning:$coffee", "LIGHTNING:${coffee.uppercase()}")) {
            val parsed = MessageLinks.parse("Pay $written. Thanks")
            assertEquals(listOf<MessageLinks.Token>(MessageLinks.Token.Text("Pay Thanks")), parsed.words)
            assertEquals(listOf(coffee), invoices(parsed))
        }
        assertEquals("the same one twice", listOf(coffee), invoices(MessageLinks.parse("$coffee and lightning:$coffee")))
    }

    @Test fun whatDoesNotReadStaysText() {
        for (written in listOf(coffee.dropLast(120), "x$coffee", "lnbc1" + "q".repeat(60), "lnbc" + "b".repeat(300))) {
            assertEquals(written, listOf<MessageLinks.Token>(MessageLinks.Token.Text(written)), MessageLinks.parse(written).words)
            assertEquals(written, MessageLine.of(written))
        }
    }

    @Test fun oneInsideAWebAddressIsPartOfTheLink() {
        val url = "https://pay.example/$coffee"
        assertEquals(listOf<MessageLinks.Token>(MessageLinks.Token.Web(url)), MessageLinks.parse(url).words)
    }

    private fun invoices(parsed: MessageLinks.Parsed) =
        parsed.items.filterIsInstance<MessageLinks.Token.Invoice>().map { it.match.invoice }
}
