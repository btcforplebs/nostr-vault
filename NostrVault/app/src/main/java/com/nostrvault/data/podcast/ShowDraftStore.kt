package com.nostrvault.data.podcast

import android.content.Context
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject

/**
 * A show's details until it is out, per owner and show, so a show left at the copy step can be finished later.
 * Apple twin `ShowDraftStore.swift`.
 */
class ShowDraftStore(context: Context) {
    private val prefs = context.applicationContext.getSharedPreferences("nv_show_drafts", Context.MODE_PRIVATE)
    private val json = Json { ignoreUnknownKeys = true }

    private fun key(show: String, owner: String) = ShowKeyRules.storeAccount(owner, show)

    fun draft(show: String, owner: String): PodcastEventBuilder.Show? =
        prefs.getString(key(show, owner), null)?.let {
            runCatching { json.decodeFromString(PodcastEventBuilder.Show.serializer(), it) }.getOrNull()
        }

    /** What the show said when this draft's edit began: blank for a show not out yet, null for an older app's draft. */
    fun from(show: String, owner: String): ShowFields? =
        prefs.getString(key(show, owner), null)?.let { runCatching { json.decodeFromString(From.serializer(), it).from }.getOrNull() }

    fun save(s: PodcastEventBuilder.Show, show: String, owner: String, from: ShowFields) {
        val draft = json.encodeToJsonElement(PodcastEventBuilder.Show.serializer(), s).jsonObject
        val whole = JsonObject(draft + ("from" to json.encodeToJsonElement(ShowFields.serializer(), from)))
        prefs.edit().putString(key(show, owner), whole.toString()).apply()
    }

    @Serializable
    private data class From(val from: ShowFields? = null)

    fun clear(show: String, owner: String) {
        prefs.edit().remove(key(show, owner)).apply()
    }
}
