package com.nostrvault.service

import android.content.Context
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.DeletedNotesStore
import com.nostrvault.di.ApplicationScope
import com.nostrvault.ui.notification.NotificationManager
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.io.File
import javax.inject.Inject
import javax.inject.Singleton

/** Says so when the relay gave up on one of your posts after 7 days ([UnsentPosts]). The message stays until tapped. */
@Singleton
class UnsentPostWatch @Inject constructor(
    @ApplicationContext private val context: Context,
    private val configStore: ConfigStore,
    private val notificationManager: NotificationManager,
    @ApplicationScope private val scope: CoroutineScope,
) {
    private val prefs by lazy { context.getSharedPreferences("unsent_posts", Context.MODE_PRIVATE) }
    private var path: String? = null
    private var waiting: List<UnsentPosts.Waiting> = emptyList()

    /** The first look runs before the relay's own, 10 s after it starts, so a post that ran out while the app was closed is seen. */
    fun start() {
        scope.launch(Dispatchers.IO) {
            while (isActive) {
                val now = System.currentTimeMillis() / 1000
                look(now)?.let { message -> launch(Dispatchers.Main) { notificationManager.showError(message) } }
                delay(UnsentPosts.nextLookMs(waiting, now))
            }
        }
    }

    /** One look at the relay's file: what to tell the person, or null. Each post is told once, also across restarts. */
    internal fun look(nowSeconds: Long): String? {
        val dir = configStore.config.value.relayDataDir?.let(::File) ?: File(context.filesDir, "relay_data")
        val file = File(dir, UnsentPosts.FILE)
        // Another owner's relay has its own file: what waited in the last one says nothing about this one.
        if (file.path != path) { path = file.path; waiting = emptyList() }
        val listed = if (file.exists()) UnsentPosts.parse(runCatching { file.readText() }.getOrDefault("")) ?: return null else emptyList()
        val told = prefs.getStringSet(TOLD, emptySet()).orEmpty()
        val news = UnsentPosts.givenUp(waiting, listed, nowSeconds)
            .filter { it.id !in told && !DeletedNotesStore.shared.contains(it.id, it.author) }
        waiting = listed
        val stillListed = listed.map { it.id }.toSet()
        val next = told.filter { it in stillListed }.toSet() + news.map { it.id }
        if (next != told) prefs.edit().putStringSet(TOLD, next).apply()
        return news.takeIf { it.isNotEmpty() }?.let(UnsentPosts::message)
    }

    private companion object { const val TOLD = "told" }
}
