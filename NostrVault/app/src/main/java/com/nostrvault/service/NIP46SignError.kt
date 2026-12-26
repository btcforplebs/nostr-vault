package com.nostrvault.service

/**
 * Why a remote (NIP-46) sign the person asked for didn't happen, in words for
 * the person. iOS `NIP46Error` (the cases a sign can end in).
 */
sealed class NIP46SignError(message: String) : IllegalStateException(message) {
    /** The Go call timed out (its own 90 s): no answer. */
    class Timeout : NIP46SignError("Your signer didn't answer in time. Open it and check for a pending request.")
    /** The whole retry window passed with no answer. */
    class NoAnswer(val seconds: Int) : NIP46SignError(
        "Your signer didn't answer in ${if (seconds >= 120) "${seconds / 60} minutes" else "$seconds seconds"}, " +
            "so nothing was sent. Check that your signer is on and reachable, then try again.",
    )
    class Offline : NIP46SignError("Couldn't reach your signer's relay. Check your connection.")
    class NotConnected(detail: String? = null) : NIP46SignError(detail ?: "Not connected to your remote signer")
    /** The person stopped waiting (Cancel), or the screen that asked went away. */
    class Cancelled : NIP46SignError("You stopped waiting for your signer, so nothing was sent.")
    class Rejected(reason: String) : NIP46SignError(
        if (reason.isBlank()) "Your signer declined the request" else "Your signer declined the request: $reason",
    )
    class SignerFailed(detail: String) : NIP46SignError("Signer error: $detail")

    companion object {
        /**
         * The Go side's reason for its last failed NIP-46 call (`NIP46LastErrorC`):
         * "timeout", "offline", "disconnected", "rejected:<msg>", "error:<detail>", or "".
         */
        fun fromBridge(raw: String?): NIP46SignError = when {
            raw.isNullOrEmpty() -> SignerFailed("no answer from the bridge")
            raw == "timeout" -> Timeout()
            raw == "offline" -> Offline()
            raw == "disconnected" -> NotConnected()
            raw.startsWith("rejected:") -> Rejected(raw.removePrefix("rejected:"))
            raw.startsWith("error:") -> SignerFailed(raw.removePrefix("error:"))
            else -> SignerFailed(raw)
        }

        /** The signer didn't answer (or couldn't be reached): worth asking again. A refusal is an answer. */
        fun meansNoAnswer(error: Throwable): Boolean =
            error is Timeout || error is NoAnswer || error is Offline || error is NotConnected

        /** The person said no, here (Cancel) or on the signer, Amber included: nothing asks again by itself. */
        fun personSaidNo(error: Throwable): Boolean = error is Cancelled || error is Rejected || error is SignerRejectedException
    }
}

/**
 * What the composer says when a remote signer didn't sign a post. The note is
 * never lost: the text stays in the composer and its draft was saved before
 * the signer was asked (meshign#33). iOS `SignerPostFailure`.
 */
object SignerPostFailure {
    const val TITLE = "Not Posted"
    const val FALLBACK_REASON = "Your signer didn't sign it."

    fun message(reason: String?): String {
        val why = reason?.trim().orEmpty()
        return "$TITLE: " + why.ifEmpty { FALLBACK_REASON } + " Your note is still here and saved as a draft."
    }
}
