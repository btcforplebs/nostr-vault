package com.nostrvault.service

/**
 * Which CLOSED reasons on the primary feed REQ mean the relay won't serve the
 * feed at all, so the outbox plan should ask elsewhere for the session. Only
 * refusals: a relay that is busy (`rate-limited:`), hit an `error:`, or is
 * shutting down would serve the feed again, and a down mark is never cleared
 * once its socket is torn down (Tron, #3465 L1).
 */
internal object FeedClosedReason {
    private val REFUSAL_PREFIXES = listOf("blocked:", "restricted:", "invalid:", "unsupported:")

    fun isRefusal(reason: String): Boolean {
        val r = reason.trim().lowercase()
        if (REFUSAL_PREFIXES.any { r.startsWith(it) }) return true
        // relay.eu.whitenoise.chat: "kind not allowed: 1"; others say "not allowed" without a prefix.
        return "not allowed" in r
    }
}
