package com.nostrvault.data.model

import org.junit.Assert.assertEquals
import org.junit.Test

/** A Cashu token in a message: a chip that copies it, and "Cashu token" where there is only a line. */
class MessageCashuTest {
    private val a = "cashuA" + "eyJ0b2tlbiI6W3sibWludCI6Imh0dHBzOi8v".repeat(3) + "=="
    private val b = "cashuB" + "o2F0gaJhaUgA_9SLj17PgGFwgaNhYQFhc3hA".repeat(3)

    @Test fun aLineSaysWhatItIs() {
        assertEquals("Cashu token", MessageLine.of(a))
        assertEquals("For you: Cashu token!", MessageLine.of("For you: cashu:$b!"))
    }

    @Test fun oneChipEachUnderTheWords() {
        val parsed = MessageLinks.parse("Take $a and cashu:$b, or $a again")
        assertEquals(listOf(a, b), parsed.items.filterIsInstance<MessageLinks.Token.Cashu>().map { it.token })
        assertEquals(listOf<MessageLinks.Token>(MessageLinks.Token.Text("Take and or again")), parsed.words)
    }

    @Test fun oneRightAfterASignIsATokenToo() {
        for (sign in listOf("@", "=", "/", "token=", "wallet.example/?token=", "-", "_", "+", "(")) {
            assertEquals(sign, listOf(a), MessageLinks.parse(sign + a).items.filterIsInstance<MessageLinks.Token.Cashu>().map { it.token })
            assertEquals(sign + "Cashu token", MessageLine.of(sign + a))
        }
    }

    @Test fun wordsAndLinksAreLeftAlone() {
        for (written in listOf("cashu", "cashuAnother day", "cashuA1", "CASHUA" + a.drop(6), "x$a")) {
            assertEquals(written, listOf<MessageLinks.Token>(MessageLinks.Token.Text(written)), MessageLinks.parse(written).words)
        }
        val url = "https://wallet.example/?token=$a"
        assertEquals(listOf<MessageLinks.Token>(MessageLinks.Token.Web(url)), MessageLinks.parse(url).words)
    }
}
