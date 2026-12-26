package com.nostrvault.service

import com.nostrvault.service.BookmarkEdit.Outcome
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.withTimeoutOrNull

/** Longer than Amber's approval screens stay open: a move can need a decrypt, an encrypt and a signature. */
private const val BOOKMARK_WAIT_MS = 300_000L

/**
 * Makes [change] to one bookmark on [author]'s kind 10003, built on the newest list the account's own relays agree on
 * ([publishMergedList]): every other tag, public or private, goes back as it was, and a move is one signed list.
 * Nothing is signed when the private part can't be opened or encrypted again, or when the relays only have a list
 * older than [lastSigned], which building on would undo. [onList] gets the newest list, with its private part when
 * that was opened on the way. Twin of iOS `BookmarkService.publish`.
 */
internal suspend fun NostrService.publishBookmarkImpl(
    entry: BookmarkList.Entry,
    change: BookmarkEdit.Change,
    author: String,
    forceOwner: Boolean,
    lastSigned: () -> NostrEvent?,
    checkedNotPrivate: (NostrEvent) -> Boolean,
    onList: (list: NostrEvent, held: List<List<String>>?, signed: Boolean) -> Unit,
): Outcome {
    if (author.isBlank()) return Outcome.NotPublished(null)
    val done = CompletableDeferred<Outcome>()
    // Set by build, read by the callbacks: all run in turn on publishMergedList's coroutine.
    var stopped: Outcome = Outcome.NotPublished(null)
    var held: List<List<String>>? = null
    publishMergedList(
        BookmarkList.KIND, author, forceOwner,
        onRefused = { done.complete(Outcome.NotPublished(it)) },
        onSigned = { onList(it, held, true); done.complete(Outcome.Saved) },
        onUnchanged = { base ->
            if (base != null && (stopped == Outcome.Saved || stopped == Outcome.AlreadyPrivate)) onList(base, held, false)
            done.complete(stopped)
        },
        onNotSigned = { done.complete(Outcome.NotPublished(null)) },
    ) { published ->
        if ((lastSigned()?.createdAt ?: 0) > (published?.createdAt ?: 0)) {
            stopped = Outcome.RelaysBehind
            return@publishMergedList null
        }
        val edited = BookmarkEdit.edited(
            published?.tags.orEmpty(), published?.content.orEmpty(), entry, change,
            checkedNotPrivate = published != null && checkedNotPrivate(published),
            // The person tapped this, so Amber may show its approval screen.
            decrypt = { text, nip04 -> decryptOwnList(author, text, nip04, mayAsk = true) },
            encrypt = { text, nip04 -> encryptOwnList(author, text, nip04) },
        )
        stopped = when (edited) {
            is BookmarkEdit.Edited.NewList -> {
                held = edited.held
                return@publishMergedList edited.tags to edited.content
            }
            is BookmarkEdit.Edited.Unchanged -> { held = edited.held; Outcome.Saved }
            is BookmarkEdit.Edited.AlreadyPrivate -> { held = edited.held; Outcome.AlreadyPrivate }
            BookmarkEdit.Edited.CannotOpen -> Outcome.CannotOpen
            BookmarkEdit.Edited.CannotSeal -> Outcome.CannotSeal
        }
        null
    }
    return withTimeoutOrNull(BOOKMARK_WAIT_MS) { done.await() } ?: Outcome.MayStillGoOut
}
