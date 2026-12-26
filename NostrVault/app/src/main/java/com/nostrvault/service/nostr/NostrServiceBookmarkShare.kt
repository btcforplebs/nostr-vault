package com.nostrvault.service

import com.nostrvault.service.shareportal.handlers.BookmarkShareHandler.Outcome
import com.nostrvault.service.shareportal.handlers.BookmarkShareTags
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Save for later from the Share Portal: one `r` tag added to [author]'s kind 10003, publicly or in the private part,
 * on the newest list the account's own relays agree on ([publishMergedList], the path [publishBookmarkImpl] uses).
 * Every other tag and private entry goes back as it was; a private part this device can't open, or can't encrypt
 * again, leaves the list untouched. Twin of iOS BookmarkShareHandler.save.
 */
internal suspend fun NostrService.publishSharedBookmarkImpl(
    url: String,
    privately: Boolean,
    author: String,
    forceOwner: Boolean,
): Outcome {
    if (author.isBlank()) return Outcome.Failed(null)
    val done = CompletableDeferred<Outcome>()
    // Set by build, read by onUnchanged: both run in turn on publishMergedList's coroutine.
    var why: Outcome? = null
    publishMergedList(
        BookmarkShareTags.KIND, author, forceOwner,
        onRefused = { done.complete(Outcome.Failed(it)) },
        onSigned = { done.complete(Outcome.Saved(privately)) },
        onUnchanged = { done.complete(why ?: Outcome.Failed(null)) },
        onNotSigned = { done.complete(Outcome.Failed("your signer didn't sign")) },
    ) { published ->
        val saved = BookmarkShareTags.saving(
            url, published?.tags.orEmpty(), published?.content.orEmpty(), privately,
            decrypt = { text, nip04 -> decryptOwnList(author, text, nip04) },
            encrypt = { text, nip04 -> encryptOwnList(author, text, nip04) },
        )
        if (saved is BookmarkShareTags.Saved.ToPublish) return@publishMergedList saved.tags to saved.content
        why = when (saved) {
            BookmarkShareTags.Saved.AlreadyPublic -> Outcome.AlreadyPublic
            BookmarkShareTags.Saved.AlreadyPrivate -> Outcome.AlreadyPrivate
            BookmarkShareTags.Saved.CannotOpen ->
                Outcome.Failed("your private bookmarks couldn't be opened here, so nothing was changed")
            else -> Outcome.Failed("your signer couldn't encrypt the private bookmark, so nothing was changed")
        }
        null
    }
    // An outside signer (Amber, a bunker) can still sign after this, so a timeout is not "not saved" (Tron, #1617).
    return withTimeoutOrNull(60_000) { done.await() } ?: Outcome.MayStillGoOut
}
