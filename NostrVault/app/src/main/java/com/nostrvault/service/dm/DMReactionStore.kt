package com.nostrvault.service

import com.nostrvault.data.model.MessageReaction
import com.nostrvault.data.model.MessageReactions
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.json.Json
import java.io.File

/**
 * The reactions in the active account's DMs, keyed by chat (DMRoom id), kept in their own file
 * beside the DM cache. Apart from the conversations on purpose: a reaction can be opened before
 * the message it reacts to (gift wraps carry random times), and it must not make a chat appear
 * in the inbox on its own.
 */
class DMReactionStore(private val scope: CoroutineScope) {
    private val _byRoom = MutableStateFlow<Map<String, List<MessageReaction>>>(emptyMap())
    val byRoom: StateFlow<Map<String, List<MessageReaction>>> = _byRoom.asStateFlow()

    private var file: File? = null
    /** Changes not on disk yet, by file: a switch may come before they are written. */
    private val unsaved = HashMap<File, Map<String, List<MessageReaction>>>()
    /** What came before the account's file was read: put on top of it once it is. Null once read. */
    private var early: MutableList<() -> Unit>? = null
    /**
     * Taken back ("sender id"): another wrap of the same reaction must not bring it back. Not saved,
     * as the phone's own relay sends the taking back again at every start.
     */
    private val takenBack = LinkedHashSet<String>()
    private val lock = Any()
    private val fileLock = Any()

    /** The account changes: nothing of the old one stays, and what comes now waits for [load]. */
    fun close() = synchronized(lock) {
        file = null
        early = ArrayList()
        takenBack.clear()
        _byRoom.value = emptyMap()
    }

    /**
     * Switches to [file]'s reactions (another account, or none with null).
     * @return false when the file could not be read: the relays have to be read again.
     */
    fun load(file: File?, current: () -> Boolean = { true }): Boolean = synchronized(fileLock) {
        var whole = true
        val saved = file?.let { f -> DMFiles.read(f, onUnreadable = { whole = false }) { json.decodeFromString(SERIALIZER, it) } }.orEmpty()
        synchronized(lock) {
            if (!current()) return whole
            this.file = file
            _byRoom.value = file?.let(unsaved::get) ?: saved
            val waited = early.orEmpty()
            early = null
            waited.forEach { it() }
        }
        whole
    }

    /** @return false when [current] says the reaction is another account's by now: it isn't filed. */
    fun add(room: String, reaction: MessageReaction, current: () -> Boolean = { true }): Boolean =
        change(room, current) { if (key(reaction.pubkey, reaction.id) in takenBack) it else MessageReactions.add(it, reaction) }

    /** Your own tap: shown even if you took the same one back a moment ago. */
    fun addOwn(room: String, reaction: MessageReaction, current: () -> Boolean = { true }): Boolean =
        change(room, current) { takenBack -= key(reaction.pubkey, reaction.id); MessageReactions.add(it, reaction) }

    /** A kind 5 from [deleter] took back the reactions [ids]. Returns as [add]. */
    fun remove(room: String, deleter: String, ids: Collection<String>, current: () -> Boolean = { true }): Boolean =
        change(room, current) {
            ids.forEach { id -> takenBack += key(deleter, id) }
            while (takenBack.size > MAX_TAKEN_BACK) takenBack -= takenBack.first()
            MessageReactions.remove(it, deleter, ids)
        }

    private fun key(who: String, id: String) = who.lowercase() + " " + id

    private fun change(room: String, current: () -> Boolean, edit: (List<MessageReaction>) -> List<MessageReaction>): Boolean =
        synchronized(lock) {
            // Inside the lock [close] takes: a switch can't come between this and the change.
            if (!current()) return false
            early?.let { it += { change(room, current, edit) }; return true }
            val all = _byRoom.value
            val before = all[room].orEmpty()
            val after = edit(before)
            if (after === before) return true
            val next = all + (room to after)
            _byRoom.value = next
            file?.let { unsaved[it] = next; save(it) }
            true
        }

    private fun save(target: File) {
        scope.launch(Dispatchers.IO) {
            synchronized(fileLock) {
                val next = synchronized(lock) { unsaved[target] } ?: return@launch
                runCatching {
                    target.parentFile?.mkdirs()
                    DMFiles.write(target, json.encodeToString(SERIALIZER, next))
                    synchronized(lock) { if (unsaved[target] === next) unsaved -= target }
                }
            }
        }
    }

    companion object {
        private const val MAX_TAKEN_BACK = 2_000
        private val json = Json { ignoreUnknownKeys = true }
        private val SERIALIZER = MapSerializer(String.serializer(), ListSerializer(MessageReaction.serializer()))
        fun fileName(accountKey: String) = "dm_reactions_$accountKey.json"
    }
}
