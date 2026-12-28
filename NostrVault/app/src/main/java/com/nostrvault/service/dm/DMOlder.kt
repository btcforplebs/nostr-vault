package com.nostrvault.service

import com.nostrvault.data.model.ChatOlder

/**
 * Whether the relays may hold messages older than those on this phone, for the
 * top of a chat. A relay can't be asked for one person's messages (a gift wrap
 * doesn't say who sent it), so the look back ([readOlder]) reads the whole
 * account, and this is about all of its chats at once.
 */
internal fun DMService.noteOlder(ownerHex: String, marks: DMReadMarks, generation: Int) {
    if (ownerHex != loadedCacheKey || switchGeneration != generation) return
    val left = externalFetchRelays(ownerHex).filterNot(marks::isDone).map { readKey(generation, ownerHex, it) }
    olderMessages.value = when {
        left.isEmpty() -> ChatOlder.NONE
        left.any { it in relaysBeingRead || it in relaysLookedBack } -> ChatOlder.LOADING
        else -> ChatOlder.UNANSWERED
    }
}
