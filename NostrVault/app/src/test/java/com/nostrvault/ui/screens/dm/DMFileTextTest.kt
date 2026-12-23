package com.nostrvault.ui.screens.dm

import com.nostrvault.data.model.MessageLine
import com.nostrvault.data.model.MessageLinks
import com.nostrvault.service.DMFile
import com.nostrvault.ui.components.MessageMentions
import com.nostrvault.ui.components.messageCopyText
import com.nostrvault.ui.screens.groups.GroupChatMedia
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** A locked file's link reads as its file wherever it is typed: in the open chat, in one line and when copied. */
class DMFileTextTest {
    private fun locked(mime: String) = DMFile.fileLink("https://files.example/x", "1".repeat(64), "2".repeat(24), null, mime)
    private val forms = listOf<(String) -> String>(
        { "($it)" }, { "[$it]" }, { "<$it>" }, { "\"$it\"" }, { "see [file]($it)." }, { "tab\t$it" }, { "$it\tafter" }, { "$it." }, { "$it!?" },
        { "see:$it" }, { "$it;$it" }, { "a\u00a0$it\u00a0b" }, { "https://a.example/1,$it" }, { "**$it**" }, { "line\r\n$it\r\nmore" }, { "\u201c$it\u201d" },
    )

    @Test fun everyFormIsTheFileAndNeverItsLink() {
        for (mime in listOf("image/png", "video/mp4", "audio/mpeg", "application/pdf")) for (form in forms) {
            val link = locked(mime)
            val text = form(link)
            val dm = DMAttachment.split(text, withVideos = true)
            assertEquals(text, listOf(link), dm.images + dm.videos + dm.files)
            for (parts in listOf(dm, GroupChatMedia.parts(text, emptyList()))) {
                val parsed = MessageLinks.parse(parts.text)
                val shown = MessageMentions.pieces(parsed.words, emptyMap()).joinToString("") {
                    when (it) {
                        is MessageMentions.Piece.Plain -> it.text
                        is MessageMentions.Piece.Link -> it.label + it.url
                        is MessageMentions.Piece.Mention -> it.label
                    }
                }
                for (words in listOf(shown, messageCopyText(parts.text).orEmpty(), MessageLine.of(text))) {
                    assertFalse("$text -> $words", "nv-dm" in words || "files.example" in words)
                }
            }
        }
    }

    @Test fun theWordsAroundItStay() {
        val link = locked("image/png")
        for ((text, words) in listOf(
            "see ($link)." to "see", "a\t$link" to "a", "Look: $link! Nice" to "Look: Nice", "($link) one\ntwo" to "one\ntwo",
            "(hi $link)" to "(hi", "plain (words)" to "plain (words)",
        )) assertEquals(text, words, DMAttachment.split(text, withVideos = true).text)
    }

    @Test fun aLockedAudioFileInAGroupCopiesAsItsName() {
        val parts = GroupChatMedia.parts("Hear (${locked("audio/mpeg")})", emptyList())
        assertEquals("Hear\nAudio", messageCopyText(parts.text))
        assertEquals("just words", messageCopyText("just words"))
        assertEquals(null, messageCopyText(null))
    }

    @Test fun oneCutShortShowsNoKey() {
        val link = locked("audio/mpeg")
        for (length in link.length - 40 until link.length) assertFalse("nv-dm" in MessageLine.of("(" + link.take(length)))
        assertTrue(MessageLine.of("x ".repeat(1_900) + "($link)").endsWith("x"))
    }
}
