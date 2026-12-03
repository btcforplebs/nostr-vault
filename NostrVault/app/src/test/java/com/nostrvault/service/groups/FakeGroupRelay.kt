package com.nostrvault.service.groups

import android.content.SharedPreferences
import com.nostrvault.data.remote.RelayConnection
import com.nostrvault.data.remote.WebSocketClient
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow

/** A group relay socket for tests: records what is sent and what the auth link was told. */
class FakeGroupRelay(val url: String) : RelayConnection {
    val sent = mutableListOf<String>()
    val forgotten = mutableListOf<String>()
    var awaiting = setOf<String>()
    var connects = 0
    var disconnects = 0
    /** Dial succeeds at once. */
    var reachable = true
    override val messages = MutableSharedFlow<String>(extraBufferCapacity = 256)
    override val connectionState = MutableStateFlow(WebSocketClient.ConnectionState.DISCONNECTED)
    override fun connect() {
        connects++
        if (reachable) connectionState.value = WebSocketClient.ConnectionState.CONNECTED
    }
    override fun send(message: String): Boolean {
        if (connectionState.value != WebSocketClient.ConnectionState.CONNECTED) return false
        sent += message
        return true
    }
    override fun disconnect() {
        disconnects++
        connectionState.value = WebSocketClient.ConnectionState.DISCONNECTED
    }
    override fun awaitsAuthRetry(id: String) = id in awaiting
    override fun forgetAuthRetry(id: String) { forgotten += id }
    fun relay(frame: String) { check(messages.tryEmit(frame)) }
}

/** In-memory SharedPreferences, strings only. */
class FakePrefs : SharedPreferences {
    val map = HashMap<String, Any?>()
    override fun getAll(): MutableMap<String, *> = map
    override fun getString(key: String?, defValue: String?) = map[key] as? String ?: defValue
    override fun getStringSet(key: String?, defValues: MutableSet<String>?) = defValues
    override fun getInt(key: String?, defValue: Int) = defValue
    override fun getLong(key: String?, defValue: Long) = defValue
    override fun getFloat(key: String?, defValue: Float) = defValue
    override fun getBoolean(key: String?, defValue: Boolean) = defValue
    override fun contains(key: String?) = map.containsKey(key)
    override fun registerOnSharedPreferenceChangeListener(l: SharedPreferences.OnSharedPreferenceChangeListener?) {}
    override fun unregisterOnSharedPreferenceChangeListener(l: SharedPreferences.OnSharedPreferenceChangeListener?) {}
    override fun edit(): SharedPreferences.Editor = object : SharedPreferences.Editor {
        override fun putString(key: String?, value: String?) = apply { map[key!!] = value }
        override fun putStringSet(key: String?, values: MutableSet<String>?) = this
        override fun putInt(key: String?, value: Int) = this
        override fun putLong(key: String?, value: Long) = this
        override fun putFloat(key: String?, value: Float) = this
        override fun putBoolean(key: String?, value: Boolean) = this
        override fun remove(key: String?) = apply { map.remove(key) }
        override fun clear() = apply { map.clear() }
        override fun commit() = true
        override fun apply() {}
    }
}
