package com.nostrvault.ui.screens.groups

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.remote.WebSocketClient
import com.nostrvault.service.groups.GroupService
import com.nostrvault.service.groups.RelayPageReader
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import javax.inject.Inject

/**
 * The other chats a relay lists, for "More chats here" under yours. Read when
 * a relay is opened, without signing in, and kept while Messages is, so
 * hopping back to a relay asks nothing again for a while.
 */
@HiltViewModel
class RelayChatsViewModel @Inject constructor(private val groups: GroupService) : ViewModel() {
    private class Kept(val reader: RelayPageReader, var readAt: Long = 0)

    private val kept = HashMap<String, Kept>()

    internal fun reader(relayUrl: String): RelayPageReader = kept.getOrPut(relayUrl) {
        Kept(
            RelayPageReader(
                relayUrl = relayUrl,
                scope = viewModelScope,
                main = Dispatchers.Main.immediate,
                parse = Dispatchers.IO,
                store = groups.relayPages,
                // answersAuth off: this relay isn't told who is looking.
                connect = { WebSocketClient(it, CoroutineScope(SupervisorJob() + Dispatchers.IO), answersAuth = false) },
                verify = groups.verify,
                services = false,
            ),
        )
    }.reader

    /** [relayUrl]'s chats are on screen. */
    fun opened(relayUrl: String) {
        val reader = reader(relayUrl)
        val state = reader.state.value
        val now = System.currentTimeMillis()
        val it = kept.getValue(relayUrl)
        if (state.listed && !state.unreachable && now - it.readAt < FRESH_MS) return
        it.readAt = now
        reader.start()
    }

    fun closed(relayUrl: String) { kept[relayUrl]?.reader?.stop() }

    override fun onCleared() { kept.values.forEach { it.reader.stop() } }

    private companion object { const val FRESH_MS = 5 * 60 * 1000L }
}
