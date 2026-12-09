package com.nostrvault.data.local

import android.content.Context
import dagger.hilt.android.qualifiers.ApplicationContext
import javax.inject.Inject
import javax.inject.Singleton

/**
 * The By person feed's "last opened" time per person, per account, on this
 * device only (SharedPreferences, not HavenConfig, so it never syncs or
 * copies). Key `<account hex>|<person hex>`, value created_at seconds of the
 * newest note seen. iOS `ByPersonSeenStore`.
 */
@Singleton
class ByPersonSeenPrefs @Inject constructor(@ApplicationContext context: Context) {
    private val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    /** Every person's last-seen time for [account], by hex pubkey. */
    fun seen(account: String): Map<String, Long> {
        if (account.isEmpty()) return emptyMap()
        val prefix = "$account|"
        return prefs.all.mapNotNull { (key, value) ->
            if (key.startsWith(prefix) && value is Long) key.removePrefix(prefix) to value else null
        }.toMap()
    }

    fun markSeen(account: String, person: String, seconds: Long) {
        if (account.isEmpty() || person.isEmpty()) return
        prefs.edit().putLong("$account|$person", seconds).apply()
    }

    companion object {
        const val PREFS = "feed_by_person"
    }
}
