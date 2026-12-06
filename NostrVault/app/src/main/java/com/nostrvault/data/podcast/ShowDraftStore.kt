package com.nostrvault.data.podcast

import android.content.Context
import kotlinx.serialization.json.Json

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

    fun save(s: PodcastEventBuilder.Show, show: String, owner: String) {
        prefs.edit().putString(key(show, owner), json.encodeToString(PodcastEventBuilder.Show.serializer(), s)).apply()
    }

    fun clear(show: String, owner: String) {
        prefs.edit().remove(key(show, owner)).apply()
    }
}
