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
    private val lock = Any()
    private val fileLock = Any()

    /** The account changes: nothing of the old one stays, and what comes now waits for [load]. */
    fun close() = synchronized(lock) {
        file = null
        early = ArrayList()
        _byRoom.value = emptyMap()
    }

    /** Switches to [file]'s reactions (another account, or none with null). */
    fun load(file: File?, current: () -> Boolean = { true }): Unit = synchronized(fileLock) {
        val saved = file?.takeIf { it.exists() }
            ?.let { f -> runCatching { json.decodeFromString(SERIALIZER, f.readText()) }.getOrNull() }
            .orEmpty()
        synchronized(lock) {
            if (!current()) return
            this.file = file
            _byRoom.value = file?.let(unsaved::get) ?: saved
            val waited = early.orEmpty()
            early = null
            waited.forEach { it() }
        }
    }

    /** @return false when [current] says the reaction is another account's by now: it isn't filed. */
    fun add(room: String, reaction: MessageReaction, current: () -> Boolean = { true }): Boolean =
        change(room, current) { MessageReactions.add(it, reaction) }

    /** A kind 5 from [deleter] took back the reactions [ids]. Returns as [add]. */
    fun remove(room: String, deleter: String, ids: Collection<String>, current: () -> Boolean = { true }): Boolean =
        change(room, current) { MessageReactions.remove(it, deleter, ids) }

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
        private val json = Json { ignoreUnknownKeys = true }
        private val SERIALIZER = MapSerializer(String.serializer(), ListSerializer(MessageReaction.serializer()))
        fun fileName(accountKey: String) = "dm_reactions_$accountKey.json"
    }
}
