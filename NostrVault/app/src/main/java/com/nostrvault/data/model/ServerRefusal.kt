package com.nostrvault.data.model

import kotlinx.serialization.Serializable

/** A media server that answered an upload with a no, or said it stored the file and then didn't have it ([lost]). */
@Serializable
data class ServerRefusal(
    /** The address as the media server list spells it. */
    val server: String,
    /** The HTTP code; 404 for a lost file. */
    val status: Int,
    /** The server's own words (`X-Reason`), when it gave any. */
    val reason: String? = null,
    val lost: Boolean = false,
    /** Epoch milliseconds. */
    val at: Long = System.currentTimeMillis(),
) {
    val host: String get() = runCatching { java.net.URI(server).host }.getOrNull()?.takeIf { it.isNotEmpty() } ?: server

    /** The same next time, and so recent that sending this server the file again now is wasted data. */
    fun isJustNow(nowMs: Long = System.currentTimeMillis()): Boolean =
        MediaPostRetry.isPermanentRefusal(status) && nowMs - at in 0..JUST_NOW_MS

    companion object {
        const val JUST_NOW_MS = 2 * 60_000L

        /** "a", "a and b", "a, b and c". */
        fun names(hosts: List<String>): String =
            if (hosts.size < 2) hosts.firstOrNull().orEmpty() else "${hosts.dropLast(1).joinToString(", ")} and ${hosts.last()}"
    }
}
