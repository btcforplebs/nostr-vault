package com.nostrvault.service

import com.nostrvault.data.model.MuteList
import com.nostrvault.service.shareportal.handlers.BookmarkShareTags

/**
 * One change to one bookmark on kind 10003, public or in the encrypted private part, and what may be published for it.
 * Pure: the signer comes in as [edited]'s `decrypt` and `encrypt`. Twin of iOS `BookmarkList.Change` and
 * `BookmarkList.edited`.
 */
object BookmarkEdit {
    /** A menu tap; [done] is what the person is told once it is saved. */
    enum class Change(val done: String) {
        /** In the public tags. An entry found in the private part stays there. */
        ADD("Bookmarked"),
        /** Out of the public tags; the private part is not touched. */
        REMOVE("Bookmark removed"),
        /** In the private part only: a new private bookmark, or a public one moved. */
        MAKE_PRIVATE("Bookmarked privately"),
        /** In the public tags only. */
        MAKE_PUBLIC("Bookmark is public now"),
        /** Out of the private part; the public tags are not touched. */
        REMOVE_PRIVATE("Private bookmark removed"),
    }

    /** What [edited] made. `held` is the private part as opened on the way, null when it wasn't. */
    sealed interface Edited {
        data class NewList(val tags: List<List<String>>, val content: String, val held: List<List<String>>?) : Edited
        /** The list already says so: nothing to sign. */
        data class Unchanged(val held: List<List<String>>?) : Edited
        /** [Change.ADD] on an entry that is a private bookmark: left private. */
        data class AlreadyPrivate(val held: List<List<String>>) : Edited
        /** The private part couldn't be opened, or isn't a list of tags. */
        data object CannotOpen : Edited
        /** The new private part couldn't be encrypted and opened again. */
        data object CannotSeal : Edited
    }

    /** How a change went. No [message] names the note: it can be a private bookmark. */
    sealed interface Outcome {
        data object Saved : Outcome
        data object AlreadyPrivate : Outcome
        data object CannotOpen : Outcome
        data object CannotSeal : Outcome
        /** The account's relays still have a list older than the one this device signed last. */
        data object RelaysBehind : Outcome
        /** The signer hasn't answered yet but may still sign (Amber, a bunker): the change may still go out. */
        data object MayStillGoOut : Outcome
        data class NotPublished(val why: String?) : Outcome

        val failed: Boolean get() = this != Saved && this != AlreadyPrivate

        fun message(change: Change): String = when (this) {
            Saved -> change.done
            AlreadyPrivate -> "Already bookmarked privately"
            CannotOpen -> "Your private bookmarks couldn't be opened, so nothing was changed"
            CannotSeal -> "Your signer couldn't encrypt the bookmark, so nothing was changed"
            RelaysBehind -> "Bookmark not saved: your relays don't have your last change yet. Try again in a moment"
            MayStillGoOut -> "Bookmark not saved yet: your signer hasn't answered. It may still go out"
            is NotPublished -> "Bookmark not saved: ${why ?: "your relays or your signer didn't answer"}"
        }
    }

    /**
     * [change] made to the newest list's [tags] and encrypted [content]. Anything but [Edited.NewList] means nothing
     * may be published. Every other tag, public or private, goes back as it was, and a move is this one list.
     *
     * The private part goes back in the encryption it came in (NIP-04 when it has "?iv=", else NIP-44; a first one is
     * NIP-44), checked by [PrivateListPart.sealed]. An emptied part is sealed as "[]", not dropped, so the vault
     * doesn't take it for a wipe. [checkedNotPrivate]: this very list was opened and [entry] isn't in its private
     * part, so [Change.ADD] needn't ask the signer again. [decrypt] and [encrypt] take the text and whether it is NIP-04.
     */
    suspend fun edited(
        tags: List<List<String>>,
        content: String,
        entry: BookmarkList.Entry,
        change: Change,
        checkedNotPrivate: Boolean = false,
        decrypt: suspend (String, Boolean) -> String?,
        encrypt: suspend (String, Boolean) -> String?,
    ): Edited {
        fun result(newTags: List<List<String>>, newContent: String, held: List<List<String>>?): Edited =
            if (newTags == tags && newContent == content) Edited.Unchanged(held) else Edited.NewList(newTags, newContent, held)

        val without = BookmarkList.toggled(tags, entry, on = false)
        val with = BookmarkList.toggled(tags, entry, on = true)
        if (change == Change.REMOVE) return result(without, content, null)
        // Already public, or known not to be private: no need to look.
        if (change == Change.ADD && (checkedNotPrivate || with == tags)) return result(with, content, null)

        val ciphertext = content.trim()
        val held = PrivateListPart.open(ciphertext, decrypt) ?: return Edited.CannotOpen
        val (newTags, newHeld) = when (change) {
            // Adding it to the public tags would show a private bookmark to everyone.
            Change.ADD -> if (BookmarkList.contains(held, entry)) return Edited.AlreadyPrivate(held) else with to held
            // The public tag moves as it is, relay hint included.
            Change.MAKE_PRIVATE -> without to
                if (BookmarkList.contains(held, entry)) held
                else held + listOf(tags.firstOrNull { BookmarkList.entry(it) == entry } ?: entry.tag)
            // Only the id or address goes public, never what else the private tag said.
            Change.MAKE_PUBLIC -> with to BookmarkList.toggled(held, entry, on = false)
            Change.REMOVE_PRIVATE, Change.REMOVE -> tags to BookmarkList.toggled(held, entry, on = false)
        }
        if (newHeld == held) return result(newTags, content, held)
        val plain = BookmarkShareTags.json(newHeld)
        if (PrivateListPart.tags(plain) != newHeld) return Edited.CannotSeal
        val sealed = PrivateListPart.sealed(plain, MuteList.isNip04(ciphertext), decrypt, encrypt) ?: return Edited.CannotSeal
        return result(newTags, sealed, newHeld)
    }
}
