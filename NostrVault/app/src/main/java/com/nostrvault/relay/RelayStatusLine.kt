package com.nostrvault.relay

import com.nostrvault.relay.RelayStatusBook.Link
import com.nostrvault.relay.RelayStatusBook.SignIn

/**
 * The words and dot the Relays page shows for one relay (Relays page plan
 * D-O10, RESEARCH/NV_RELAYS_PAGE_PLAN_2026_11_29.md §3), from what the app's
 * sockets saw ([RelayStatusBook]) and the page's own probe. Free of Android
 * types so plain unit tests run it.
 */
object RelayStatusLine {
    /** Green online, yellow connecting or slow, red not answering, grey switched off or not known yet. */
    enum class Dot { GREEN, YELLOW, RED, GREY }

    /** The page's probe, without the UI type: null speed and null why = still checking. */
    data class Probe(val ms: Int? = null, val why: String? = null, val checking: Boolean = false)

    data class Line(
        val dot: Dot,
        /** "Online · 120 ms", "Slow · 720 ms", "Not answering · timed out", "Asks to sign in", "Sign-in refused". */
        val text: String,
        val online: Boolean,
        /** Show the "Signed in" badge. */
        val signedIn: Boolean,
    )

    const val SLOW_MS = 500

    /**
     * One relay's line. [on] false greys the dot only: the words still say
     * what the relay is doing, so a switched-off relay can be judged before
     * it is switched back on.
     */
    fun line(status: RelayStatusBook.RelayStatus?, probe: Probe?, on: Boolean = true): Line {
        val socketUp = status?.link == Link.ONLINE
        val ms = probe?.ms ?: status?.speedMs?.toInt()
        val (dot, words, online) = when {
            socketUp || probe?.ms != null -> {
                val slow = ms != null && ms > SLOW_MS
                Triple(if (slow) Dot.YELLOW else Dot.GREEN, (if (slow) "Slow" else "Online") + (ms?.let { " · $it ms" } ?: ""), true)
            }
            status?.link == Link.CONNECTING || probe?.checking == true -> Triple(Dot.YELLOW, "Connecting", false)
            probe?.why != null -> Triple(Dot.RED, "Not answering · ${probe.why}", false)
            status?.lastError != null -> Triple(Dot.RED, "Not answering · ${status.lastError}", false)
            else -> Triple(Dot.GREY, "Not checked yet", false)
        }
        val text = when (status?.signIn) {
            SignIn.ASKED -> "Asks to sign in"
            SignIn.REFUSED -> "Sign-in refused"
            else -> words
        }
        return Line(if (on) dot else Dot.GREY, text, online, status?.signIn == SignIn.SIGNED_IN)
    }

    /** "5 of 6 relays online" and its dot: green all, yellow some, red none. Null with no relay switched on. */
    fun summary(onlineByRelay: Map<String, Boolean>): Pair<String, Dot>? {
        val m = onlineByRelay.size
        if (m == 0) return null
        val n = onlineByRelay.values.count { it }
        val dot = when (n) { m -> Dot.GREEN; 0 -> Dot.RED; else -> Dot.YELLOW }
        return "$n of $m relays online" to dot
    }

    /**
     * The book's relays by [RelayMatrix.key], so "wss://relay.x.com/" from a
     * socket and "wss://relay.x.com" in a list meet. Two spellings of one
     * relay: the one with a socket up wins, then the one touched last.
     */
    fun byMatrixKey(statuses: Collection<RelayStatusBook.RelayStatus>): Map<String, RelayStatusBook.RelayStatus> {
        val out = HashMap<String, RelayStatusBook.RelayStatus>()
        for (s in statuses) {
            val k = RelayMatrix.key(s.url)
            val had = out[k]
            if (had == null || rank(s) > rank(had)) out[k] = s
        }
        return out
    }

    private fun rank(s: RelayStatusBook.RelayStatus): Long =
        (if (s.link == Link.ONLINE) 1L shl 62 else 0L) + s.touchedMs

    /** The Sign-in section's value. */
    fun signInText(status: RelayStatusBook.RelayStatus?): String = when (status?.signIn) {
        null, SignIn.NOT_ASKED -> "Not asked"
        SignIn.ASKED -> "Asks to sign in"
        SignIn.SIGNED_IN -> "Signed in"
        SignIn.REFUSED -> status.signInDetail?.takeIf { it.isNotBlank() }?.let { "Refused: $it" } ?: "Sign-in refused"
    }

    /** The Sign-in section's button (plan §4 question 1, Logen 2026-11-29); same words as web's SIGN_IN_NOW. */
    const val SIGN_IN_NOW = "Sign in now"

    /**
     * Show [SIGN_IN_NOW]: the relay asked to sign in and is still waiting
     * ([SignIn.ASKED], not signed in or refused), and [canSignInNow] says the
     * app won't sign by itself (RelayAuthResponder.canSignInNow).
     */
    fun showsSignInNow(status: RelayStatusBook.RelayStatus?, canSignInNow: Boolean): Boolean =
        status?.signIn == SignIn.ASKED && canSignInNow

    /** The line under the button after a tap: [started] = a connection began signing. */
    fun signInNowResult(started: Boolean): String =
        if (started) "Signing in… your signer may ask you to approve it."
        else "No connection to this relay is waiting to sign in right now. Try again when it asks."

    /** Log lines newest first, "14:02 Connected", a repeat as "(×3)"; [time] formats a clock time. */
    fun logLines(status: RelayStatusBook.RelayStatus?, time: (Long) -> String): List<String> =
        status?.log.orEmpty().asReversed().map { l ->
            time(l.atMs) + " " + l.text + if (l.repeats > 1) " (×${l.repeats})" else ""
        }
}
