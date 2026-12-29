package com.nostrvault.ui.screens.dm

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

/** One photo or video waiting to go out; [failure] is why the last try didn't send. */
internal data class DMPickedItem<T>(val id: Long, val media: T, val failure: String? = null)

/**
 * The photos and videos picked for the next DM, in the order added, up to [DMMultiAttach.MAX_ITEMS]
 * (Apple DMAttachmentTray). Only the picker's Uri is held until each one's turn to send, so ten picks
 * don't hold ten photos in memory. [discard] deletes a pasted copy when it leaves the tray unsent.
 */
internal class DMAttachmentTray<T>(private val discard: (T) -> Unit) {
    private val _items = MutableStateFlow<List<DMPickedItem<T>>>(emptyList())
    val items: StateFlow<List<DMPickedItem<T>>> = _items.asStateFlow()
    private var nextId = 0L

    val isEmpty get() = _items.value.isEmpty()
    fun room(nip04: Boolean) = DMMultiAttach.room(_items.value.size, nip04)

    /** Adds what fits, in order; in NIP-04 a pick replaces the one there. What doesn't fit is discarded. */
    fun add(media: List<T>, nip04: Boolean): Int {
        if (nip04 && media.isNotEmpty()) discardAll()
        val fits = DMMultiAttach.accepted(media, _items.value.size, nip04)
        media.drop(fits.size).forEach(discard)
        _items.update { list -> list + fits.map { DMPickedItem(nextId++, it) } }
        return fits.size
    }

    fun remove(id: Long) {
        val item = _items.value.firstOrNull { it.id == id } ?: return
        _items.update { list -> list.filterNot { it.id == id } }
        discard(item.media)
    }

    /** Gone out: off the tray; the sender deletes its own copy. */
    fun sent(id: Long) = _items.update { list -> list.filterNot { it.id == id } }

    fun markFailed(id: Long, reason: String) =
        _items.update { list -> list.map { if (it.id == id) it.copy(failure = reason) else it } }

    fun clearFailures() = _items.update { list -> list.map { it.copy(failure = null) } }

    /** Empties the tray for someone else to keep: nothing is discarded. */
    fun takeAll(): List<T> = _items.value.map { it.media }.also { _items.value = emptyList() }

    fun discardAll() {
        val old = _items.value
        _items.value = emptyList()
        old.forEach { discard(it.media) }
    }
}
