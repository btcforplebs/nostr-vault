package com.nostrvault.service.feedback

import com.nostrvault.service.DMMessage
import com.nostrvault.service.DMSendState
import com.nostrvault.service.feedback.FeedbackForm.Question
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** Settings › Send feedback: what goes into the private message, who gets it, and how far it got. */
class FeedbackFormTest {
    private val device = FeedbackForm.deviceLine("3.5.4", 182, "Android phone")

    /** The data part of an npub as hex (its checksum is not looked at). */
    private fun hex(npub: String): String {
        val bits = npub.removePrefix("npub1").dropLast(6).toList()
            .joinToString("") { "qpzry9x8gf2tvdw0s3jn54khce6mua7l".indexOf(it).toString(2).padStart(5, '0') }
        return bits.take(256).chunked(4).joinToString("") { it.toInt(2).toString(16) }
    }

    @Test fun `it goes to the Nostr Vault account, not the developer's own`() {
        assertEquals(FeedbackForm.RECIPIENT, hex("npub1fa05cayzx9xze32d2nhxnp7vhf42mkvpf9zr8xa9keq35tlrps5q7k0z97"))
        val settings = File("src/main/java/com/nostrvault/ui/screens/settings/SettingsScreen.kt").readText()
        val shown = Regex("npub1[a-z0-9]{58}").find(settings)!!.value
        assertNotEquals(FeedbackForm.RECIPIENT, hex(shown))
    }

    @Test fun `the questions and the recipient are the iPhone's`() {
        val apple = File("../../HavenApp/HavenApp/Models/FeedbackForm.swift").readText()
        val questions = Regex("""case \w+ = "([^"]+)"""").findAll(apple).map { it.groupValues[1] }.toList()
        assertEquals(questions, Question.entries.map { it.words })
        assertTrue(apple.contains("static let recipient = \"${FeedbackForm.RECIPIENT}\""))
    }

    @Test fun `one answer is enough, none or blanks is not`() {
        assertNull(FeedbackForm(device).message)
        val blank = FeedbackForm(device, mapOf(Question.WORKED to "  \n "))
        assertFalse(blank.isAnswered)
        assertNull(blank.message)
        assertTrue(FeedbackForm(device, mapOf(Question.NEXT to "Folders")).isAnswered)
    }

    @Test fun `the message is the answers in order and the device line only`() {
        val form = FeedbackForm(device, mapOf(Question.NEXT to "Folders\n", Question.TRIED to " Backup, Pixel 9"))
        assertEquals(
            "Nostr Vault feedback\n\nWhat did you try, and on which device?\nBackup, Pixel 9\n\n" +
                "One thing you'd want next.\nFolders\n\nNostr Vault 3.5.4 (182), Android phone",
            form.message,
        )
    }

    @Test fun `the device line can be taken out`() {
        val form = FeedbackForm(device, mapOf(Question.WORKED to "Search"), addsDevice = false)
        assertEquals("Nostr Vault feedback\n\nWhat worked well?\nSearch", form.message)
    }

    private fun bubble(id: String, state: DMSendState?, why: String? = null) =
        DMMessage(id, "hi", 1, "me", isFromMe = true, sendState = state, failure = why)

    @Test fun `progress follows its own bubble`() {
        val other = bubble("other", DMSendState.FAILED, "no")
        assertEquals(FeedbackProgress.Sending, FeedbackProgress.of("a", listOf(other, bubble("a", DMSendState.SENDING))))
        assertEquals(FeedbackProgress.Sent, FeedbackProgress.of("a", listOf(other, bubble("a", null))))
        assertEquals(
            FeedbackProgress.Failed("None of their 2 relays took it."),
            FeedbackProgress.of("a", listOf(other, bubble("a", DMSendState.FAILED, "None of their 2 relays took it."))),
        )
        assertEquals("a bubble that is gone never counts as sent", FeedbackProgress.Failed(FeedbackProgress.UNKNOWN), FeedbackProgress.of("a", listOf(other)))
    }
}
