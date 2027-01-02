package com.nostrvault.service

import android.util.Log
import com.nostrvault.relay.RelayStatusBook
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import java.util.concurrent.ConcurrentHashMap

/**
 * NIP-42 sign-in on the feed and post sockets (Relays page plan D-O9,
 * RESEARCH/NV_RELAYS_PAGE_PLAN_2026_11_29.md §4). Until now only the DM read
 * ([DMReadAuth]) and the own Vault answered a relay's AUTH; a paid relay in
 * your own list kept the feed empty and refused your posts without a word.
 *
 * The rules (Logen, via Tod 2026-11-29):
 * - Sign in only to relays in your own lists (Your relays + Messages, with
 *   your Vaults). Never to look-up relays or a follow's relay.
 * - Automatically only when the app holds the key. A bunker or Amber account
 *   is never prompted on its own: the relay shows "Asks to sign in" and the
 *   relay page's "Sign in now" calls [signInNow].
 * - One AUTH per connection, never a loop (DMReadAuth's rule): a relay that
 *   turns the AUTH down, or refuses again after accepting it, is given up on
 *   for this app run, and a signer that didn't sign is not asked again.
 *
 * The result goes into the status book ([RelayStatusRecorder]), and the REQs
 * and EVENTs the relay refused with "auth-required:" are sent again after its
 * OK. [com.nostrvault.data.remote.WebSocketClient]s made with `answersAuth`
 * feed every frame they send and receive through a [RelayAuthLink].
 */
object RelayAuthResponder {
    /** What the responder needs from the app; [NostrService.installRelayAuth] provides it. */
    interface Policy {
        /** The active account's hex pubkey, or "". */
        val account: String
        /** Whether [url] is in the active account's own lists. */
        fun isOwnRelay(url: String): Boolean
        /** True when the app signs without asking anyone (a key in the app). */
        fun signsSilently(): Boolean
        /** False for a read-only npub: nothing here can sign, so "Sign in now" is never offered. */
        fun canSign(): Boolean = true
        /** A kind 22242 for [url] and [challenge] signed as [account]: (id, event JSON), or null. */
        suspend fun sign(url: String, challenge: String, account: String, silentOnly: Boolean): Pair<String, String>?
    }

    @Volatile private var policy: Policy? = null
    /**
     * How long a socket that refused with `auth-required:` waits for the
     * relay's AUTH challenge before it hands held CLOSEDs and posts their
     * refusal (a relay that never sends one; Tron, #3211).
     */
    internal var challengeWaitMs = CHALLENGE_WAIT_MS
    internal const val CHALLENGE_WAIT_MS = 5_000L

    internal var scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val links = ConcurrentHashMap<String, MutableSet<RelayAuthLink>>()

    /** "account|relay key" pairs whose sign-in failed this app run. */
    private val givenUp = ConcurrentHashMap.newKeySet<String>()

    fun install(policy: Policy) { this.policy = policy }

    /**
     * Set by DMService: on "Sign in now", start one DM read of the relay that
     * signs once; true when one started. The DM read never signs in by itself
     * for a bunker or Amber account, so this is its only way in.
     */
    @Volatile var dmReadSignInNow: ((String) -> Boolean)? = null

    /** Whether the active account signs in without asking anyone (a key in the app). */
    fun signsSilently(): Boolean = policy?.signsSilently() == true

    internal fun policy(): Policy? = policy

    fun link(url: String, send: (String) -> Boolean): RelayAuthLink {
        val link = RelayAuthLink(url, send)
        links.getOrPut(RelayStatusBook.key(url)) { ConcurrentHashMap.newKeySet() }.add(link)
        return link
    }

    internal fun release(link: RelayAuthLink) {
        links[RelayStatusBook.key(link.url)]?.remove(link)
    }

    /**
     * The relay page's "Sign in now": sign in on every open connection to
     * [url] that has a challenge waiting, asking a bunker or Amber if need be.
     * Clears an earlier give-up for this relay (the user asked). True when at
     * least one connection started signing.
     */
    fun signInNow(url: String): Boolean {
        val p = policy ?: return false
        if (p.account.isEmpty() || !p.isOwnRelay(url)) return false
        givenUp.remove(giveUpKey(p.account, url))
        var started = false
        for (link in links[RelayStatusBook.key(url)].orEmpty()) {
            if (link.signInNow()) started = true
        }
        // The DM read's short-lived sockets (DMReadAuth): one read of this relay that signs once.
        if (dmReadSignInNow?.invoke(url) == true) started = true
        return started
    }

    /**
     * The relay page shows "Sign in now" for [url] (with the book at "Asks to
     * sign in"): one of your own relays, an account that can sign, and the
     * app won't sign by itself — a bunker or Amber account, or a sign-in the
     * signer didn't sign this app run. Twin of web's `canSignInNow` (#2807).
     */
    fun canSignInNow(url: String): Boolean {
        val p = policy ?: return false
        val account = p.account
        if (account.isEmpty() || !p.canSign() || !p.isOwnRelay(url)) return false
        return !p.signsSilently() || giveUpKey(account, url) in givenUp
    }

    /** How one [signInFor] ended. */
    sealed class SignInFor {
        /** Signed in: the refused event went out again; its answer comes as an OK. */
        data object Resent : SignInFor()
        /** The signer declined, didn't sign, or the socket went away first. */
        data object NotSigned : SignInFor()
        /** The relay turned the sign-in down. */
        data class Refused(val why: String) : SignInFor()
    }

    /**
     * Create a group (GroupAdmin): the relay refused event [eventId] with
     * `auth-required:` and this account doesn't sign in by itself (a bunker or
     * Amber). Asks the signer once, on the one socket that refused that event
     * and nowhere else, and sends the event again once the relay accepts the
     * sign-in. [done] is told once how it ended, off the main thread. False
     * when nothing was asked: not a group or own relay, a Never connect relay,
     * an account that signs silently (it already signed in or gave up), or no
     * socket holds [eventId].
     */
    fun signInFor(url: String, eventId: String, done: (SignInFor) -> Unit): Boolean {
        val p = policy ?: return false
        if (p.account.isEmpty() || !p.canSign() || p.signsSilently() || !p.isOwnRelay(url)) return false
        if (com.nostrvault.relay.RelayBlocklist.isBlocked(url)) return false
        val link = links[RelayStatusBook.key(url)].orEmpty().firstOrNull { it.holds(eventId) } ?: return false
        return link.signInFor(eventId, done)
    }

    /** Whether this account signs in to [url] without anyone asking. */
    internal fun signsAutomatically(url: String): Boolean {
        val p = policy ?: return false
        val account = p.account
        return account.isNotEmpty() && p.signsSilently() && p.isOwnRelay(url) && giveUpKey(account, url) !in givenUp
    }

    internal fun giveUp(account: String, url: String) {
        if (account.isNotEmpty()) givenUp.add(giveUpKey(account, url))
    }

    private fun giveUpKey(account: String, url: String) = "$account|${RelayStatusBook.key(url)}"

    internal fun resetForTests() {
        policy = null
        challengeWaitMs = CHALLENGE_WAIT_MS
        dmReadSignInNow = null
        links.clear()
        givenUp.clear()
    }
}

/**
 * One socket's NIP-42 state, shared by its reader thread, its senders and the
 * signer. [newSocket] starts a fresh state for each socket the client dials.
 */
class RelayAuthLink internal constructor(val url: String, private val send: (String) -> Boolean) {
    private var state = RelayAuthState()
    /** Bumped by [newSocket]; a signature for an older socket is not sent. */
    private var connection = 0
    private var account = ""
    /** The [connection] whose wait for a late challenge is armed; see [RelayAuthResponder.challengeWaitMs]. */
    private var challengeWaitFor = -1

    /**
     * Told when this socket's sign-in ends: true after the refused frames
     * were sent again, false when it gave up or never signed. The client
     * hands a CLOSED it held back ([awaitsRetry]) to its readers on false.
     */
    @Volatile var onSettled: ((resent: Boolean) -> Unit)? = null

    /** The one [RelayAuthResponder.signInFor] in progress on this socket, told once how it ended. */
    private var signInForDone: ((RelayAuthResponder.SignInFor) -> Unit)? = null
    /** [signInForDone] came before the relay's challenge: ask the signer when it arrives. */
    private var signInOnChallenge = false

    @Synchronized fun newSocket() {
        settleSignInFor(RelayAuthResponder.SignInFor.NotSigned)
        state = RelayAuthState()
        connection++
        account = RelayAuthResponder.policy()?.account.orEmpty()
    }

    /** A frame this client sent: REQs and EVENTs are kept for a resend, CLOSE forgets one. */
    fun sent(text: String) {
        if (!RelayAuthState.isKept(text)) return
        synchronized(this) { state.sent(text) }
    }

    /** A frame from the relay; only AUTH, CLOSED and OK are read. */
    fun receive(text: String) {
        val type = RelayStatusRecorder.frameType(text) ?: return
        if (type == "NOTICE") return
        val frame = runCatching { Json.parseToJsonElement(text) as? JsonArray }.getOrNull() ?: return
        val auto = { RelayAuthResponder.signsAutomatically(url) }
        var silent = true
        val (step, conn, arm) = synchronized(this) {
            var step = state.receive(frame, auto)
            // A signInFor that came before the challenge: ask the signer now.
            if (signInOnChallenge && step == RelayAuthState.Step.None && state.challenge != null) {
                signInOnChallenge = false
                step = state.signManually()
                silent = false
            }
            val arm = challengeWaitFor != connection && state.waitsForChallenge()
            if (arm) challengeWaitFor = connection
            Triple(step, connection, arm)
        }
        if (arm) armChallengeWait(conn)
        apply(step, conn, silent)
    }

    /** No AUTH challenge in time after a refusal: stop holding this socket's refused frames. */
    private fun armChallengeWait(conn: Int) {
        RelayAuthResponder.scope.launch {
            delay(RelayAuthResponder.challengeWaitMs)
            val settled = synchronized(this@RelayAuthLink) { conn == connection && state.noChallenge() }
            if (settled) {
                Log.d(TAG, "No sign-in challenge from $url: passing the refusals on")
                settleSignInFor(RelayAuthResponder.SignInFor.NotSigned)
                onSettled?.invoke(false)
            }
        }
    }

    /**
     * True while the relay refused [id] for sign-in and this link is still
     * signing in: [com.nostrvault.data.remote.LookupSocketPool] keeps waiting
     * for the answer to the resend instead of ending with the refusal.
     */
    fun awaitsRetry(id: String): Boolean {
        val auto = { RelayAuthResponder.signsAutomatically(url) }
        return synchronized(this) { state.awaitsRetry(id, auto) }
    }

    /**
     * Never send [id] again after a sign-in ([RelayAuthState.forget]): its
     * sender gave up on it (a group send, join or leave that showed as failed).
     */
    fun forget(id: String) = synchronized(this) { state.forget(id) }

    /** The relay accepted this socket's sign-in. */
    val isSignedIn: Boolean get() = synchronized(this) { state.isAccepted }

    /** The socket is gone for good (our own disconnect). */
    fun release() = RelayAuthResponder.release(this)

    /** The relay refused [id] for sign-in on this socket and it would be sent again after one. */
    internal fun holds(id: String): Boolean = synchronized(this) { state.holds(id) }

    /** See [RelayAuthResponder.signInFor]. One at a time per socket. */
    internal fun signInFor(id: String, done: (RelayAuthResponder.SignInFor) -> Unit): Boolean {
        val (step, conn) = synchronized(this) {
            if (signInForDone != null || !state.holds(id)) return false
            val step = state.signManually()
            if (step !is RelayAuthState.Step.Sign) {
                // No challenge yet (it may come just after the refusal): sign when it does.
                if (state.challenge != null || !state.waitsForChallenge()) return false
                signInOnChallenge = true
            }
            signInForDone = done
            step to connection
        }
        if (step is RelayAuthState.Step.Sign) apply(step, conn, silent = false)
        return true
    }

    private fun settleSignInFor(how: RelayAuthResponder.SignInFor) {
        val done = synchronized(this) {
            signInForDone.also { signInForDone = null; signInOnChallenge = false }
        } ?: return
        done(how)
    }

    internal fun signInNow(): Boolean {
        val (step, conn) = synchronized(this) { state.signManually() to connection }
        if (step !is RelayAuthState.Step.Sign) return false
        apply(step, conn, silent = false)
        return true
    }

    private fun apply(step: RelayAuthState.Step, conn: Int, silent: Boolean) {
        when (step) {
            RelayAuthState.Step.None -> Unit
            is RelayAuthState.Step.Sign -> {
                val who = synchronized(this) { account }
                RelayAuthResponder.scope.launch {
                    val p = RelayAuthResponder.policy()
                    // A socket dialled for another account (or none) never signs and
                    // never writes a give-up: it goes back to Idle and stays quiet.
                    if (p == null || who.isEmpty() || p.account != who) {
                        val current = synchronized(this@RelayAuthLink) {
                            (conn == connection).also { if (it) state.signAborted() }
                        }
                        // A stale socket's abort must not release the new socket's held CLOSEDs.
                        if (current) { settleSignInFor(RelayAuthResponder.SignInFor.NotSigned); onSettled?.invoke(false) }
                        return@launch
                    }
                    val signed = runCatching { p.sign(url, step.challenge, who, silent) }.getOrNull()
                    val next = synchronized(this@RelayAuthLink) {
                        if (conn != connection) return@launch
                        if (signed == null && p.account != who) { state.signAborted(); null }
                        else if (signed == null) state.signFailed() else { state.authSent(signed.first); null }
                    }
                    if (signed == null && next !is RelayAuthState.Step.GiveUp) {
                        // Aborted (the account changed): nothing more will come for a held CLOSED.
                        settleSignInFor(RelayAuthResponder.SignInFor.NotSigned)
                        onSettled?.invoke(false)
                        return@launch
                    }
                    if (next != null) apply(next, conn, silent) else send("[\"AUTH\",${signed!!.second}]")
                }
            }
            is RelayAuthState.Step.Resend -> {
                RelayStatusRecorder.signedIn(url)
                Log.d(TAG, "Signed in to $url: sending ${step.frames.size} refused frame(s) again")
                step.frames.forEach { send(it) }
                settleSignInFor(RelayAuthResponder.SignInFor.Resent)
                onSettled?.invoke(true)
            }
            is RelayAuthState.Step.GiveUp -> {
                if (step.byRelay) RelayStatusRecorder.signInRefused(url, step.why)
                Log.d(TAG, "Sign-in to $url given up: ${step.why}")
                RelayAuthResponder.giveUp(synchronized(this) { account }, url)
                settleSignInFor(if (step.byRelay) RelayAuthResponder.SignInFor.Refused(step.why) else RelayAuthResponder.SignInFor.NotSigned)
                onSettled?.invoke(false)
            }
        }
    }

    private companion object { const val TAG = "RelayAuth" }
}

/**
 * The NIP-42 answer on one socket, free of Android and of signing so plain
 * unit tests run it. Feed it every REQ / EVENT / CLOSE sent ([sent]) and every
 * AUTH / CLOSED / OK received ([receive]).
 */
class RelayAuthState(private val keep: Int = KEEP) {
    sealed class Step {
        data object None : Step()
        /** Sign a kind 22242 for this challenge, then [authSent] its id (or [signFailed]). */
        data class Sign(val challenge: String) : Step()
        /** The relay accepted the AUTH: send these refused frames again. */
        data class Resend(val frames: List<String>) : Step()
        /**
         * Stop signing in to this relay for the app run. [byRelay]: the relay
         * said no; false when we never signed (no key, signer declined), which
         * leaves the relay at "Asks to sign in" rather than "Sign-in refused".
         */
        data class GiveUp(val why: String, val byRelay: Boolean = true) : Step()
    }

    private sealed class Phase {
        data object Idle : Phase()
        data object Signing : Phase()
        data class Sent(val id: String) : Phase()
        data object Accepted : Phase()
        /** [refused]: the relay said no (a manual retry won't help on this socket). */
        data class Done(val refused: Boolean) : Phase()
    }

    var challenge: String? = null
        private set
    private var phase: Phase = Phase.Idle
    /** REQ sub id or EVENT id -> the frame, oldest first, at most [keep]. */
    private val frames = object : LinkedHashMap<String, String>() {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, String>?) = size > keep
    }
    private val waiting = LinkedHashSet<String>()
    /** Sent again after the sign-in and not answered yet: [awaitsRetry] stays true for them. */
    private val resent = LinkedHashSet<String>()
    /** The challenge didn't come in time ([noChallenge]): later refusals are not held. */
    private var challengeLate = false

    fun sent(text: String) {
        // REQ and CLOSE: only the sub id is read. A feed REQ carries every
        // followed author, and parsing it whole cost main ~160 ms (LAUNCH-4).
        when {
            text.startsWith(REQ_HEAD) -> secondString(text)?.let { frames.remove(it); frames[it] = text }
            text.startsWith(CLOSE_HEAD) -> secondString(text)?.let { frames.remove(it); waiting.remove(it); resent.remove(it) }
            else -> {
                val array = runCatching { Json.parseToJsonElement(text) as? JsonArray }.getOrNull() ?: return
                if (array.str(0) != "EVENT") return
                ((array.getOrNull(1) as? JsonObject)?.get("id") as? JsonPrimitive)?.content?.let {
                    frames.remove(it); frames[it] = text
                }
            }
        }
    }

    fun receive(frame: JsonArray, auto: () -> Boolean): Step {
        // The answer to a resent frame has come (accepted or not): stop waiting on it.
        if (frame.str(0) == "OK" || frame.str(0) == "CLOSED") frame.str(1)?.let { resent.remove(it) }
        return answer(frame, auto)
    }

    private fun answer(frame: JsonArray, auto: () -> Boolean): Step = when (frame.str(0)) {
        "AUTH" -> {
            val value = frame.str(1)
            if (value.isNullOrEmpty() || phase != Phase.Idle) Step.None
            else {
                challenge = value
                startIfAllowed(auto)
            }
        }
        "CLOSED" -> refused(frame.str(1), frame.str(2), auto)
        "OK" -> {
            val id = frame.str(1)
            val sent = phase as? Phase.Sent
            if (sent != null && id == sent.id) {
                val accepted = (frame.getOrNull(2) as? JsonPrimitive)?.booleanOrNull ?: false
                if (accepted) {
                    phase = Phase.Accepted
                    // Posts wait for the resend's OK ([awaitsRetry]); a REQ's answer is its events.
                    val again = waiting.mapNotNull { id -> frames[id]?.also { if (it.startsWith(EVENT_HEAD)) resent.add(id) } }
                    waiting.clear()
                    Step.Resend(again)
                } else {
                    phase = Phase.Done(refused = true)
                    Step.GiveUp("refused: ${frame.str(3).orEmpty()}".trimEnd(' ', ':'))
                }
            } else if ((frame.getOrNull(2) as? JsonPrimitive)?.booleanOrNull == false) {
                refused(id, frame.str(3), auto)
            } else Step.None
        }
        else -> Step.None
    }

    fun authSent(id: String) {
        if (phase == Phase.Signing) phase = Phase.Sent(id)
    }

    /** The relay accepted this socket's AUTH. */
    val isAccepted: Boolean get() = phase == Phase.Accepted

    /**
     * The sender gave up on [id] (an EVENT or REQ): it must not go out again
     * when a later sign-in is accepted. Groups: a send, join or leave that
     * already showed as failed would otherwise reach the relay behind the
     * user's back (Tron, #2940).
     */
    fun forget(id: String) {
        frames.remove(id)
        waiting.remove(id)
        resent.remove(id)
    }

    /** [id] was refused for sign-in and waits to be sent again once this socket signs in. */
    fun holds(id: String): Boolean = id in waiting && id in frames

    /** Refused for sign-in with no challenge yet, and the wait for it isn't over. */
    fun waitsForChallenge(): Boolean = phase == Phase.Idle && challenge == null && !challengeLate && waiting.isNotEmpty()

    /** The challenge didn't come in time: drop the refused frames; true when that ended a wait. */
    fun noChallenge(): Boolean {
        if (phase != Phase.Idle || challenge != null || challengeLate) return false
        challengeLate = true
        waiting.clear()
        return true
    }

    /** Signing was not tried (the socket belongs to another account): back to Idle, no give-up. */
    fun signAborted() {
        if (phase == Phase.Signing) phase = Phase.Idle
    }

    fun signFailed(): Step {
        if (phase != Phase.Signing) return Step.None
        phase = Phase.Done(refused = false)
        return Step.GiveUp("not signed", byRelay = false)
    }

    /** "Sign in now": a challenge is here and this socket hasn't signed or been refused. */
    fun signManually(): Step {
        val ch = challenge ?: return Step.None
        val retry = phase == Phase.Idle || phase == Phase.Done(refused = false)
        if (!retry) return Step.None
        phase = Phase.Signing
        return Step.Sign(ch)
    }

    fun awaitsRetry(id: String, auto: () -> Boolean): Boolean {
        // Sent again after the sign-in: its answer is one round trip away.
        if (id in resent && phase == Phase.Accepted) return true
        if (id !in waiting) return false
        return when (phase) {
            Phase.Signing, is Phase.Sent -> true
            // Refused before the challenge came: it is on its way (for a while).
            Phase.Idle -> challenge == null && !challengeLate && auto()
            else -> false
        }
    }

    private fun refused(id: String?, reason: String?, auto: () -> Boolean): Step {
        if (id == null || reason == null || !AuthRequired.anywhere(reason) || id !in frames) return Step.None
        return when (phase) {
            Phase.Accepted -> {
                phase = Phase.Done(refused = true)
                Step.GiveUp("still refused after sign-in: $reason")
            }
            // Not signed: held like Idle, so the next tap on Create can ask again.
            is Phase.Done -> { if (phase == Phase.Done(refused = false)) waiting.add(id); Step.None }
            else -> {
                waiting.add(id)
                startIfAllowed(auto)
            }
        }
    }

    /** [auto] is asked last: it reads the account's lists and signer. */
    private fun startIfAllowed(auto: () -> Boolean): Step {
        val ch = challenge
        if (phase != Phase.Idle || ch == null || !auto()) return Step.None
        phase = Phase.Signing
        return Step.Sign(ch)
    }

    private fun JsonArray.str(i: Int): String? = (getOrNull(i) as? JsonPrimitive)?.takeIf { it.isString }?.content

    companion object {
        const val KEEP = 200

        private const val REQ_HEAD = "[\"REQ\","
        private const val CLOSE_HEAD = "[\"CLOSE\","
        private const val EVENT_HEAD = "[\"EVENT\""

        /**
         * The JSON string after the frame's type (`["REQ","<this>",...`), read
         * without parsing the rest of [text]; null when it isn't a string.
         */
        internal fun secondString(text: String): String? {
            var i = text.indexOf(',') + 1
            if (i <= 0) return null
            while (i < text.length && text[i].isWhitespace()) i++
            if (i >= text.length || text[i] != '"') return null
            val start = i++
            while (i < text.length) {
                when (text[i]) {
                    '\\' -> i += 2
                    '"' -> return runCatching {
                        (Json.parseToJsonElement(text.substring(start, i + 1)) as? JsonPrimitive)?.content
                    }.getOrNull()
                    else -> i++
                }
            }
            return null
        }

        /** A sent frame worth reading: REQ, EVENT or CLOSE (one prefix check for the rest). */
        fun isKept(text: String): Boolean =
            text.startsWith("[\"REQ\"") || text.startsWith("[\"EVENT\"") || text.startsWith("[\"CLOSE\"")
    }
}
