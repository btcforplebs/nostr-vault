package com.nostrvault.service

import com.nostrvault.service.BookmarkEdit.Change
import com.nostrvault.service.BookmarkEdit.Edited
import com.nostrvault.service.shareportal.handlers.BookmarkShareTags
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Base64

/**
 * Private bookmarks (the encrypted part of kind 10003): what each tap writes, and that nothing is written when the
 * signer can't decrypt or encrypt. Apple twin: BookmarkPrivateEditTests.swift, same cases.
 */
class BookmarkPrivateEditTest {
    private val id = "a".repeat(64)
    private val pk = "b".repeat(64)
    private val note = BookmarkList.Entry.Event(id)

    /** Stand-in ciphers: base64 with the scheme's mark, so each opens only its own. */
    private fun seal(s: String, nip04: Boolean): String =
        Base64.getEncoder().encodeToString(((if (nip04) "04" else "44") + s).toByteArray()) + if (nip04) "?iv=x" else ""
    private fun open(s: String, nip04: Boolean): String {
        val text = String(Base64.getDecoder().decode(s.replace("?iv=x", "")))
        check(text.startsWith(if (nip04) "04" else "44")) { "refused" }
        return text.drop(2)
    }
    private fun sealed(tags: List<List<String>>, nip04: Boolean = false) = seal(BookmarkShareTags.json(tags), nip04)
    private fun e(vararg v: String) = listOf("e", *v)

    private fun edit(
        tags: List<List<String>>, content: String, change: Change, checked: Boolean = false, entry: BookmarkList.Entry = note,
        decrypt: suspend (String, Boolean) -> String? = ::open,
        encrypt: suspend (String, Boolean) -> String? = ::seal,
    ): Edited = runBlocking { BookmarkEdit.edited(tags, content, entry, change, checked, decrypt, encrypt) }

    private fun assertList(tags: List<List<String>>, content: String, out: Edited, why: String = "") {
        assertTrue("$why got $out", out is Edited.NewList)
        assertEquals(why, tags to content, (out as Edited.NewList).let { it.tags to it.content })
    }

    @Test fun bookmarkPrivatelyStartsANip44PartAndKeepsPublicTags() {
        val tags = listOf(listOf("t", "nostr"), e("other"))
        assertList(tags, sealed(listOf(e(id))), edit(tags, "", Change.MAKE_PRIVATE))
    }

    @Test fun bookmarkPrivatelyKeepsEveryPrivateTagAndTheScheme() {
        val held = listOf(listOf("t", "x"), e("one", "wss://hint"), listOf("r", "https://x/y"), listOf("unknown", "1", "", "é\"\\"))
        for (nip04 in listOf(false, true)) {
            assertList(emptyList(), sealed(held + listOf(e(id)), nip04), edit(emptyList(), sealed(held, nip04), Change.MAKE_PRIVATE))
        }
    }

    @Test fun moveToPrivateTakesEveryPublicCopyOutAndKeepsTheHint() {
        val tags = listOf(e(id, "wss://hint"), listOf("t", "x"), e(id.uppercase()), e("other"))
        assertList(
            listOf(listOf("t", "x"), e("other")), sealed(listOf(e("one"), e(id, "wss://hint"))),
            edit(tags, sealed(listOf(e("one"))), Change.MAKE_PRIVATE),
        )
    }

    @Test fun moveToPrivateWhenAlreadyInBothOnlyDropsThePublicOne() {
        val content = sealed(listOf(e(id)))
        // Not sealed again.
        assertList(listOf(listOf("t", "x")), content, edit(listOf(e(id), listOf("t", "x")), content, Change.MAKE_PRIVATE))
        assertTrue(edit(listOf(listOf("t", "x")), content, Change.MAKE_PRIVATE) is Edited.Unchanged)
    }

    @Test fun moveToPublicPublishesOnlyTheId() {
        assertList(
            listOf(listOf("t", "x"), e(id)), sealed(listOf(e("one"))),
            edit(listOf(listOf("t", "x")), sealed(listOf(e(id, "wss://secret", "my note"), e("one"))), Change.MAKE_PUBLIC),
        )
    }

    @Test fun removingTheLastPrivateOneSealsAnEmptyListNotNothing() {
        assertList(listOf(e("other")), sealed(emptyList()), edit(listOf(e("other")), sealed(listOf(e(id))), Change.REMOVE_PRIVATE))
        assertTrue("a public copy isn't touched", edit(listOf(e(id)), "", Change.REMOVE_PRIVATE) is Edited.Unchanged)
    }

    @Test fun anArticleMovesByItsAddress() {
        val article = BookmarkList.Entry.Address("30023:$pk:my-post")
        assertList(emptyList(), sealed(listOf(article.tag)), edit(listOf(article.tag), "", Change.MAKE_PRIVATE, entry = article))
        assertList(listOf(article.tag), sealed(emptyList()), edit(emptyList(), sealed(listOf(article.tag)), Change.MAKE_PUBLIC, entry = article))
    }

    @Test fun aSignerThatCannotDecryptChangesNothing() {
        for (change in listOf(Change.MAKE_PRIVATE, Change.MAKE_PUBLIC, Change.REMOVE_PRIVATE)) {
            assertEquals("$change", Edited.CannotOpen, edit(listOf(e(id)), sealed(listOf(e(id))), change, decrypt = { _, _ -> error("refused") }))
            assertEquals("$change", Edited.CannotOpen, edit(listOf(e(id)), sealed(listOf(e(id))), change, decrypt = { _, _ -> null }))
        }
    }

    @Test fun aPartThatIsNotAListOfTagsIsNeverWrittenOver() {
        for (plain in listOf("", " \n", "not json", """{"e":"x"}""", """[["e",1]]""", """["e"]""")) {
            for (change in listOf(Change.ADD, Change.MAKE_PRIVATE)) {
                assertEquals("$change: $plain", Edited.CannotOpen, edit(emptyList(), seal(plain, false), change))
            }
        }
    }

    /** The signer answers the first decrypt with nothing, then works: the new part would open again fine, with every private bookmark gone. */
    @Test fun anEmptyDecryptAnswerNeverWipesThePrivatePart() {
        val held = (0 until 50).map { e("note$it") }
        for (change in Change.entries - Change.REMOVE) {
            var calls = 0
            assertEquals("$change", Edited.CannotOpen, edit(emptyList(), sealed(held), change, decrypt = { s, nip04 ->
                if (calls++ == 0) "" else open(s, nip04)
            }))
        }
    }

    @Test fun aSignerThatCannotEncryptChangesNothing() {
        val bad = listOf<Pair<String, suspend (String, Boolean) -> String?>>(
            "refuses" to { _, _ -> error("refused") },
            "no answer" to { _, _ -> null },
            "empty" to { _, _ -> "" },
            "another text" to { _, nip04 -> seal("[]", nip04) },
            "the other scheme" to { s, nip04 -> seal(s, !nip04) },
        )
        for ((what, encrypt) in bad) {
            assertEquals(what, Edited.CannotSeal, edit(listOf(e(id)), sealed(listOf(e("one"))), Change.MAKE_PRIVATE, encrypt = encrypt))
        }
    }

    /** Encrypt and decrypt both hand the text back: it "opens again", but the bookmark would be readable by everyone. */
    @Test fun aSignerThatEchoesThePlaintextIsRefused() {
        assertEquals(Edited.CannotSeal, edit(emptyList(), "", Change.MAKE_PRIVATE, decrypt = { s, _ -> s }, encrypt = { s, _ -> s }))
    }

    @Test fun thePlainBookmarkNeverMakesAPrivateOnePublic() {
        assertTrue(edit(emptyList(), sealed(listOf(e(id))), Change.ADD) is Edited.AlreadyPrivate)
        val other = sealed(listOf(e("one")))
        assertList(listOf(e(id)), other, edit(emptyList(), other, Change.ADD))
    }

    /** The note may be in the part that won't open, so a plain Bookmark is refused. Removing a public one needs no look. */
    @Test fun withAnUnreadablePrivatePartAddIsRefusedAndRemoveKeepsIt() {
        val refuse: suspend (String, Boolean) -> String? = { _, _ -> error("refused") }
        assertEquals(Edited.CannotOpen, edit(emptyList(), " unreadable ", Change.ADD, decrypt = refuse))
        assertList(emptyList(), " unreadable ", edit(listOf(e(id)), " unreadable ", Change.REMOVE, decrypt = refuse))
    }

    @Test fun aCheckedListIsNotOpenedAgain() {
        val out = edit(emptyList(), sealed(emptyList()), Change.ADD, checked = true, decrypt = { _, _ -> throw AssertionError("asked the signer") })
        assertList(listOf(e(id)), sealed(emptyList()), out)
    }

    /** Every change on a mixed list: all other tags, public and private, in their order. */
    @Test fun oneChangeTouchesOneEntry() {
        val public = listOf(listOf("title", "x"), e("p1", "wss://h", "mark"), listOf("a", "30023:$pk:d"), listOf("odd"), emptyList())
        val private = listOf(listOf("r", "https://x"), e("q1", "wss://h"), listOf("a", "30023:$pk:z:y"), listOf("odd"), emptyList())
        for (nip04 in listOf(false, true)) for (inPublic in listOf(false, true)) for (inPrivate in listOf(false, true)) for (change in Change.entries) {
            val tags = if (inPublic) public.take(2) + listOf(e(id)) + public.drop(2) else public
            val held = if (inPrivate) private.take(1) + listOf(e(id)) + private.drop(1) else private
            val out = edit(tags, sealed(held, nip04), change)
            val why = "$change public=$inPublic private=$inPrivate nip04=$nip04"
            if (out !is Edited.NewList) { assertTrue("$why $out", out is Edited.Unchanged || out is Edited.AlreadyPrivate); continue }
            val after = PrivateListPart.tags(open(out.content, nip04))!!
            assertEquals(why, public, out.tags.filter { it != e(id) })
            assertEquals(why, private, after.filter { it != e(id) })
            val now = (e(id) in out.tags) to (e(id) in after)
            val want = when (change) {
                Change.ADD -> true to inPrivate
                Change.REMOVE -> false to inPrivate
                Change.MAKE_PRIVATE -> false to true
                Change.MAKE_PUBLIC -> true to false
                Change.REMOVE_PRIVATE -> inPublic to false
            }
            assertEquals(why, want, now)
        }
    }
}
