package com.nostrvault.service

import com.nostrvault.data.model.ServerRefusal
import java.util.concurrent.ConcurrentHashMap

/**
 * How each server last said no to an upload of a blob, so the
 * waiting-post queue can tell "every server said no to this file" (stop
 * trying) from "a server didn't answer" (try later). Keyed by sha256, then by
 * the server address as the mirror list spells it. iOS `BlossomRefusals`.
 */
object BlossomRefusals {
    private val bySha = ConcurrentHashMap<String, ConcurrentHashMap<String, ServerRefusal>>()

    /** [reason]: the server's words with its no (BUD-01 `X-Reason`). [lost]: it said "stored" but doesn't have the file. */
    fun record(sha256: String, server: String, status: Int, reason: String? = null, lost: Boolean = false) {
        bySha.getOrPut(sha256) { ConcurrentHashMap() }[server] =
            ServerRefusal(server, status, reason?.trim()?.takeIf { it.isNotEmpty() }, lost)
    }

    fun clear(sha256: String) {
        bySha.remove(sha256)
    }

    /** What was recorded for [sha256] since the last [clear], and forget it. */
    fun take(sha256: String): List<ServerRefusal> = bySha.remove(sha256)?.values?.toList().orEmpty()
}
