package com.nostrvault.service

import com.nostrvault.data.model.MessageReaction
import com.nostrvault.data.model.MessageReactions
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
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

    @Volatile private var file: File? = null
    private val lock = Any()

    /** Switches to [file]'s reactions (another account, or none with null). */
    fun load(file: File?) {
        synchronized(lock) {
            this.file = file
            _byRoom.value = file?.takeIf { it.exists() }
                ?.let { f -> runCatching { json.decodeFromString(SERIALIZER, f.readText()) }.getOrNull() }
                .orEmpty()
        }
    }

    fun add(room: String, reaction: MessageReaction) = change(room) { MessageReactions.add(it, reaction) }

    /** A kind 5 from [deleter] took back the reactions [ids]. */
    fun remove(room: String, deleter: String, ids: Collection<String>) = change(room) { MessageReactions.remove(it, deleter, ids) }

    private fun change(room: String, edit: (List<MessageReaction>) -> List<MessageReaction>) {
        val target = file
        var changed = false
        _byRoom.update { all ->
            val before = all[room].orEmpty()
            val after = edit(before)
            changed = after !== before
            if (changed) all + (room to after) else all
        }
        if (changed && target != null) save(target)
    }

    private fun save(target: File) {
        scope.launch(Dispatchers.IO) {
            synchronized(lock) {
                // Switched since: this snapshot is the old account's.
                if (file !== target) return@launch
                runCatching {
                    target.parentFile?.mkdirs()
                    target.writeText(json.encodeToString(SERIALIZER, _byRoom.value))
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
