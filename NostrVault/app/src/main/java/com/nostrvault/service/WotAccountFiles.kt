package com.nostrvault.service

import java.io.File

/**
 * The web of trust files the relay keeps per account ([WotFeedFiles]). The relay deletes a removed account's only at
 * its next full build, and one that is running then writes them once more.
 */
internal object WotAccountFiles {
    private val NAME = Regex(
        "(?:${WotFeedFiles.ACCOUNT_CACHE_PREFIX}|${WotFeedFiles.ACCOUNT_LINKS_PREFIX})([0-9a-f]{64})\\.json(?:\\.tmp)?",
    )

    /** [hex] was removed from this phone. What a running relay still writes goes with [keepOnly]. */
    fun forget(filesDir: File, hex: String) = deleteWhere(filesDir) { it == hex }

    /** The files of accounts not in [here] go. The relay builds one again if it needs it. */
    fun keepOnly(filesDir: File, here: Set<String>) = deleteWhere(filesDir) { it !in here }

    private fun deleteWhere(filesDir: File, gone: (String) -> Boolean) {
        File(filesDir, "relay_data").listFiles { f -> NAME.matchEntire(f.name)?.groupValues?.get(1)?.let(gone) == true }
            ?.forEach { it.delete() }
    }
}
