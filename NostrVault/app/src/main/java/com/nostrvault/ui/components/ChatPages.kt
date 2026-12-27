package com.nostrvault.ui.components

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.listSaver
import androidx.compose.runtime.setValue

/** What a chat needs to know about its messages, private or in a group. */
internal class ChatRows<T>(val id: (T) -> String, val at: (T) -> Long, val mine: (T) -> Boolean)

/**
 * The part of a chat that is drawn: from [fromId] down to the newest, or just
 * the newest [PAGE] when the reader hasn't gone further up. Held by a message,
 * not by a count, so nothing at the top falls out as new ones arrive.
 */
internal data class ChatWindow(val fromId: String? = null, val fromAt: Long = 0) {
    fun <T> start(items: List<T>, rows: ChatRows<T>): Int {
        val newestPage = (items.size - PAGE).coerceAtLeast(0)
        val id = fromId ?: return newestPage
        val at = items.indexOfFirst { rows.id(it) == id }.takeIf { it >= 0 }
            ?: items.indexOfFirst { rows.at(it) >= fromAt }.takeIf { it >= 0 } // it was deleted
            ?: newestPage
        return minOf(at, newestPage)
    }

    /** One more page at the top. */
    fun <T> older(items: List<T>, rows: ChatRows<T>): ChatWindow = from(items, rows, start(items, rows) - PAGE)

    /** Reaches up to message [id] and a few before it; null when the chat doesn't hold it. */
    fun <T> upTo(items: List<T>, rows: ChatRows<T>, id: String): ChatWindow? {
        val at = items.indexOfFirst { rows.id(it) == id }
        return when {
            at < 0 -> null
            at - ABOVE >= start(items, rows) -> this
            else -> from(items, rows, at - ABOVE)
        }
    }

    private fun <T> from(items: List<T>, rows: ChatRows<T>, index: Int): ChatWindow =
        items.getOrNull(index.coerceAtLeast(0))?.let { ChatWindow(rows.id(it), rows.at(it)) } ?: this

    companion object {
        const val PAGE = 50
        private const val ABOVE = 10
    }
}

/**
 * Where the reader is in a chat. At the end, the chat stays there whatever
 * arrives, one message or a burst. Reading older ones, nothing moves, and
 * [hasNew] offers the way down. Your own message always goes to the end.
 */
internal class ChatPlace {
    var atEnd by mutableStateOf(true)
        private set
    /** Something new came while the reader was further up. */
    var hasNew by mutableStateOf(false)
        private set
    var window by mutableStateOf(ChatWindow())
    /** A message to go to, once it is drawn. */
    var goTo by mutableStateOf<String?>(null)

    private var newestId: String? = null
    private var newestAt = 0L
    private var ownId: String? = null
    private var ownAt = 0L

    fun moved(toEnd: Boolean) {
        atEnd = toEnd
        if (toEnd) hasNew = false
    }

    /** The messages changed. True when the chat should be at its end now. */
    fun <T> update(items: List<T>, rows: ChatRows<T>): Boolean {
        val newest = items.lastOrNull() ?: return false
        val own = items.lastOrNull(rows.mine)
        val first = newestId == null
        // An older one is what a delete leaves as the newest: not new.
        val isNew = rows.id(newest) != newestId && rows.at(newest) >= newestAt
        val ownIsNew = !first && own != null && rows.id(own) != ownId && rows.at(own) >= ownAt
        newestId = rows.id(newest)
        newestAt = rows.at(newest)
        own?.let { ownId = rows.id(it); ownAt = rows.at(it) }
        if (ownIsNew) moved(toEnd = true)
        else if (isNew && !first && !atEnd) hasNew = true
        return ownIsNew || (atEnd && (isNew || first))
    }

    companion object {
        /** Kept over a trip to another screen, so coming back leaves the reader where they were. */
        val Saver = listSaver<ChatPlace, Any>(
            save = {
                listOf(it.atEnd, it.hasNew, it.window.fromId.orEmpty(), it.window.fromAt, it.newestId.orEmpty(), it.newestAt, it.ownId.orEmpty(), it.ownAt)
            },
            restore = { s ->
                ChatPlace().apply {
                    atEnd = s[0] as Boolean
                    hasNew = s[1] as Boolean
                    window = ChatWindow((s[2] as String).ifEmpty { null }, s[3] as Long)
                    newestId = (s[4] as String).ifEmpty { null }
                    newestAt = s[5] as Long
                    ownId = (s[6] as String).ifEmpty { null }
                    ownAt = s[7] as Long
                }
            },
        )
    }
}

/** A tapped search result: the message its chat opens at. Taken once by that chat. */
internal object ChatOpenAt {
    private var held: Pair<Any, String>? = null
    @Synchronized fun set(chat: Any, messageId: String?) { held = messageId?.let { chat to it } }
    @Synchronized fun take(chat: Any): String? = held?.takeIf { it.first == chat }?.second.also { held = null }
}
