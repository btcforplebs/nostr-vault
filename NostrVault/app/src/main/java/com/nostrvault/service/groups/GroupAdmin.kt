package com.nostrvault.service.groups

import com.nostrvault.data.model.groups.GroupAdminFrames
import com.nostrvault.data.model.groups.GroupFrames
import com.nostrvault.data.model.groups.GroupInfo
import com.nostrvault.data.model.groups.GroupList10009
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupSend
import com.nostrvault.service.RelayAuthResponder
import kotlinx.coroutines.CancellableContinuation
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume

/**
 * Making a group and running it: create (9007, then a full 9002), edit its
 * details (9002), remove someone (9001), delete a message (9005), make an
 * invite code (9009) and delete the group (9008). Each one is signed as the
 * account it started under (GroupSending.sign) and waits for its relay's OK,
 * so the screen shows "done" or the relay's own words, never a guess. A
 * refused or unanswered one is withdrawn from its socket, as GroupSending does.
 *
 * The relay decides who may do what: the app only offers the admin tools to
 * someone in the relay-signed 39001 (GroupAdminFrames.isAdmin).
 * Runs on [GroupService.main]. Apple twin: GroupService+Admin.swift (Tory).
 */
class GroupAdmin internal constructor(private val g: GroupService) {
    internal class Pending(
        val ref: GroupRef,
        val kind: Int,
        val machine: GroupSend,
        val frame: String,
        val continuation: CancellableContinuation<GroupSend.State>,
        /** Set only for a Create's 9007: told when the signer is asked to sign in (see [answered]). */
        val onAskingSigner: (() -> Unit)? = null,
        /** The Create tap it belongs to, so a Cancel before the refusal still stops it. */
        val ticket: CreateTicket? = null,
    ) {
        /** The relay's answer timer, or the signer's while it is asked. */
        var timer: Job? = null
        /** This tap already asked the signer: never a second time. */
        var signInAsked = false
        /** The signer approved and the socket sent it again: it may be made now, so a Cancel lets it finish. */
        var resent = false
    }

    /** One tap on Create, so Cancel (the screen closing) can stop it. */
    internal class CreateTicket {
        var cancelled = false
        /** Its 9007, once sent. */
        var pendingId: String? = null
    }

    /**
     * Asks the signer to sign in on the socket that refused a Create's 9007
     * (RelayAuthResponder.signInFor); a seam for tests.
     */
    internal var signInFor: (String, String, (RelayAuthResponder.SignInFor) -> Unit) -> Boolean =
        RelayAuthResponder::signInFor

    internal val pending = HashMap<String, Pending>()
    /**
     * The created_at of the last admin event signed for each group. Relays
     * order moderation events by created_at, so two in the same second (the
     * 9002 right after its 9007, or an edit then Invite only) can apply out of
     * order (Tom, pyramid): the next one waits for a later second.
     */
    private val lastSignedAt = HashMap<GroupRef, Long>()

    sealed class Created {
        /** Made. [warning]: the group exists but its details didn't save (the relay's reason). */
        data class Ok(val ref: GroupRef, val warning: String?) : Created()
        data class Failed(val reason: String) : Created()
    }

    // ── Create ───────────────────────────────────────────────────────────

    /**
     * Makes a group on [relayUrl] with [details]: a 9007, and once the relay
     * takes it, the full 9002. Only then is it added to the rows and the
     * account's kind 10009. A refusal (not one of the relay's creators) returns
     * the relay's reason and saves nothing. Runs on the service's scope like a
     * join, so a screen that closes can't skip the cleanup.
     */
    suspend fun create(
        relayUrl: String,
        details: GroupAdminFrames.Details,
        onAskingSigner: () -> Unit = {},
    ): Created {
        val ticket = CreateTicket()
        val work = g.scope.async(g.main) { createNow(relayUrl, details, onAskingSigner, ticket) }
        try {
            return work.await()
        } catch (e: CancellationException) {
            // Cancel or Back: the create goes on in the service only if it may already be made.
            g.scope.launch(g.main) { abandon(ticket) }
            throw e
        }
    }

    /**
     * The screen that tapped Create closed. Before its 9007 is sent, nothing
     * goes out. While the signer is asked, the 9007 is withdrawn, so a later
     * approval sends neither it nor the 9002 and adds no group. Once the 9007
     * was sent without a sign-in, or resent after one, the relay may have made
     * the group, so the create finishes and the row is added.
     */
    private fun abandon(t: CreateTicket) {
        t.cancelled = true
        val id = t.pendingId ?: return
        val p = pending[id] ?: return
        if (!p.signInAsked || p.resent) return
        finish(id) { GroupSend.State.Failed(CANCELLED) }
    }

    private suspend fun createNow(
        relayUrl: String,
        details: GroupAdminFrames.Details,
        onAskingSigner: () -> Unit,
        ticket: CreateTicket,
    ): Created {
        if (!g.sending.canSign) return Created.Failed(GroupSending.READ_ONLY)
        if (details.name.isBlank()) return Created.Failed(NEEDS_NAME)
        val ref = when (val parsed = GroupRef.make(relayUrl, GroupAdminFrames.newGroupId(), g.allowLoopback)) {
            is GroupRef.Parsed.Ok -> parsed.ref
            is GroupRef.Parsed.Refused -> return Created.Failed(BAD_RELAY)
        }
        val gen = g.generation
        // Like a join: the app may sign in to this relay while it works.
        g.joiningRelays[ref.relayUrl] = (g.joiningRelays[ref.relayUrl] ?: 0) + 1
        g.updateRelayKeys()
        try {
            // Only this tap may ask a bunker or Amber to sign in, and only to this relay.
            val made = submit(ref, GroupAdminFrames.CREATE_GROUP, GroupAdminFrames.createTags(ref), onAskingSigner, ticket)
            if (gen != g.generation) return Created.Failed(GroupService.ACCOUNT_CHANGED)
            if (made is GroupSend.State.Failed) return Created.Failed(made.reason)
            val edited = submit(ref, GroupAdminFrames.EDIT_METADATA, GroupAdminFrames.metadataTags(ref, details))
            if (gen != g.generation) return Created.Failed(GroupService.ACCOUNT_CHANGED)
            val store = g.store().joined(GroupList10009.Entry(ref, GroupInfo.cleanName(details.name)), g.allowLoopback)
            if (details.closed) g.list.createdClosed += ref
            g.save(store)
            g.apply(store.shown(g.allowLoopback))
            g.reopen(ref)
            g.listChanged()
            return Created.Ok(ref, (edited as? GroupSend.State.Failed)?.reason)
        } finally {
            if (gen == g.generation) {
                val left = (g.joiningRelays[ref.relayUrl] ?: 1) - 1
                if (left <= 0) g.joiningRelays.remove(ref.relayUrl) else g.joiningRelays[ref.relayUrl] = left
                g.updateRelayKeys()
                g.closeIdleSockets()
            }
        }
    }

    // ── Admin tools ──────────────────────────────────────────────────────

    /** Sets the name, about, photo and open/closed (a full 9002). Null when the relay took it, else why not. */
    suspend fun edit(ref: GroupRef, details: GroupAdminFrames.Details): String? {
        if (details.name.isBlank()) return NEEDS_NAME
        val keep = g.states.value[ref]?.info?.kept.orEmpty()
        return run(ref, GroupAdminFrames.EDIT_METADATA, GroupAdminFrames.metadataTags(ref, details, keep))
    }

    /** Turns invite-only on or off, keeping every other detail as the relay has it. */
    suspend fun setClosed(ref: GroupRef, closed: Boolean): String? {
        val info = g.states.value[ref]?.info ?: return NOT_LOADED
        return edit(ref, GroupAdminFrames.Details.from(info).copy(closed = closed))
    }

    /** Removes [pubkey] from the group (9001). */
    suspend fun remove(ref: GroupRef, pubkey: String): String? =
        run(ref, com.nostrvault.data.model.groups.GroupKinds.REMOVE_USER, GroupAdminFrames.removeTags(ref, pubkey))

    /** Deletes message [eventId] for everyone (9005); it leaves this chat once the relay takes it. */
    suspend fun deleteMessage(ref: GroupRef, eventId: String): String? {
        val why = run(ref, GroupAdminFrames.DELETE_EVENT, GroupAdminFrames.deleteEventTags(ref, eventId))
        if (why == null) {
            val timeline = g.timelines[ref]
            if (timeline != null && timeline.remove(eventId.lowercase())) g.update(ref) { it.copy(messages = timeline.messages) }
        }
        return why
    }

    /** Makes an invite code (9009). The code, or the relay's reason it refused. */
    suspend fun invite(ref: GroupRef): Result<String> {
        val code = GroupAdminFrames.newInviteCode()
        val why = run(ref, GroupAdminFrames.CREATE_INVITE, GroupAdminFrames.inviteTags(ref, code))
        return if (why == null) Result.success(code) else Result.failure(Refused(why))
    }

    /** Deletes the group (9008); once the relay takes it, the row goes and the 10009 is written. */
    suspend fun deleteGroup(ref: GroupRef): String? {
        val why = run(ref, GroupAdminFrames.DELETE_GROUP, GroupAdminFrames.deleteGroupTags(ref))
        if (why == null) g.sending.forget(ref)
        return why
    }

    class Refused(reason: String) : Exception(reason)

    private suspend fun run(ref: GroupRef, kind: Int, tags: List<List<String>>): String? =
        g.scope.async(g.main) {
            if (!g.sending.canSign) return@async GroupSending.READ_ONLY
            if (g.entries.value.none { it.ref == ref }) return@async "You're not in this group."
            val gen = g.generation
            val result = submit(ref, kind, tags)
            if (gen != g.generation) return@async GroupService.ACCOUNT_CHANGED
            (result as? GroupSend.State.Failed)?.reason
        }.await()

    // ── Sending and answers ──────────────────────────────────────────────

    /** Signs, sends and waits for the relay's answer. Ends Sent or Failed, never pending. */
    private suspend fun submit(
        ref: GroupRef,
        kind: Int,
        tags: List<List<String>>,
        onAskingSigner: (() -> Unit)? = null,
        ticket: CreateTicket? = null,
    ): GroupSend.State {
        val gen = g.generation
        lastSignedAt[ref]?.let { last ->
            val wait = (last + 1) * 1000 - g.now()
            if (wait > 0) delay(wait)
        }
        if (gen != g.generation) return GroupSend.State.Failed(GroupService.ACCOUNT_CHANGED)
        if (ticket?.cancelled == true) return GroupSend.State.Failed(CANCELLED)
        val signed = g.sending.sign(kind, "", tags) ?: return GroupSend.State.Failed(GroupSending.NOT_SIGNED)
        if (gen != g.generation) return GroupSend.State.Failed(GroupService.ACCOUNT_CHANGED)
        // Closed before it went out (the signer may have been slow to sign it): it never does.
        if (ticket?.cancelled == true) return GroupSend.State.Failed(CANCELLED)
        lastSignedAt[ref] = maxOf(lastSignedAt[ref] ?: 0, signed.event.createdAt)
        return suspendCancellableCoroutine { cont ->
            val id = signed.event.id
            val p = Pending(ref, kind, GroupSend(id), signed.frame, cont, onAskingSigner, ticket)
            pending[id] = p
            ticket?.pendingId = id
            if (!g.socket(ref.relayUrl).publish(signed.frame)) {
                finish(id) { it.disconnected() }
                return@suspendCancellableCoroutine
            }
            arm(p, GroupSend.DEADLINE_MS) { it.expire() }
        }
    }

    /** (Re)starts [p]'s one timer: after [ms], [step] ends it if it is still waiting. */
    private fun arm(p: Pending, ms: Long, step: (GroupSend) -> GroupSend.State?) {
        val gen = g.generation
        val id = p.machine.eventId
        p.timer?.cancel()
        p.timer = g.scope.launch(g.main) {
            delay(ms)
            if (gen == g.generation && pending[id] === p) finish(id, step)
        }
    }

    /**
     * A Create's 9007 refused with `auth-required:` and nobody signing in (a
     * bunker or Amber account): the tap on Create is the user asking, so ask
     * the signer once, on that socket, then the relay gets the 9007 once more.
     * True when the signer was asked; the create then waits for it.
     */
    private fun askSignerOnce(p: Pending, answer: GroupFrames.Answer.Ok): Boolean {
        if (p.onAskingSigner == null || p.signInAsked || !GroupFrames.isAuthRequired(answer.message)) return false
        // Cancelled before the relay asked for a sign-in: never ask the signer; withdrawn below.
        if (p.ticket?.cancelled == true) {
            finish(p.machine.eventId) { GroupSend.State.Failed(CANCELLED) }
            return true
        }
        p.signInAsked = true
        val id = p.machine.eventId
        val gen = g.generation
        val asked = signInFor(p.ref.relayUrl, id) { how ->
            g.scope.launch(g.main) {
                if (gen != g.generation || pending[id] !== p) return@launch
                when (how) {
                    // Sent again: the relay's answer to it decides, on the normal timer.
                    RelayAuthResponder.SignInFor.Resent -> {
                        p.resent = true
                        arm(p, GroupSend.DEADLINE_MS) { it.expire() }
                    }
                    RelayAuthResponder.SignInFor.NotSigned -> finish(id) { GroupSend.State.Failed(SIGN_IN_FIRST) }
                    is RelayAuthResponder.SignInFor.Refused -> finish(id) { GroupSend.State.Failed(SIGN_IN_REFUSED) }
                }
            }
        }
        if (!asked) return false
        // The machine now takes the next answer (to the resend) as final.
        p.machine.record(answer, willResend = true)
        arm(p, SIGN_IN_WAIT_MS) { GroupSend.State.Failed(SIGN_IN_FIRST) }
        p.onAskingSigner.invoke()
        return true
    }

    /** An OK for one of ours, from the relay it went to. */
    internal fun answered(answer: GroupFrames.Answer.Ok, socket: GroupSocket, willResend: Boolean) {
        val p = pending[answer.eventId] ?: return
        if (p.ref.relayUrl != socket.url) return
        // A 9007 the relay says it already has is not ours: the id is taken (or
        // was deleted), so "created" would be false (Tom, pyramid).
        if (p.kind == GroupAdminFrames.CREATE_GROUP && !answer.accepted && answer.message.lowercase().startsWith("duplicate:")) {
            finish(answer.eventId) { GroupSend.State.Failed(GroupFrames.reason(answer.message)) }
            return
        }
        if (!willResend && askSignerOnce(p, answer)) return
        finish(answer.eventId) { it.record(answer, willResend) }
    }

    private fun finish(id: String, step: (GroupSend) -> GroupSend.State?) {
        val p = pending[id] ?: return
        val next = step(p.machine) ?: return
        if (next == GroupSend.State.Sending) return
        pending.remove(id)
        p.timer?.cancel()
        // Refused or unanswered: it must not reach the relay later.
        if (next is GroupSend.State.Failed) g.sockets[p.ref.relayUrl]?.withdraw(p.frame, id)
        if (p.continuation.isActive) p.continuation.resume(next)
    }

    /** Ends everything in progress (account switch). */
    internal fun cancelAll(why: String) {
        pending.values.forEach {
            it.timer?.cancel()
            if (it.continuation.isActive) it.continuation.resume(GroupSend.State.Failed(why))
        }
        pending.clear()
        lastSignedAt.clear()
    }

    companion object {
        const val NEEDS_NAME = "Give the group a name."
        const val BAD_RELAY = "That relay address doesn't look right. Group relays use wss://."
        const val NOT_LOADED = "The group's details haven't loaded yet."
        const val ASKING_SIGNER = "Approve the sign-in in your signer app."
        const val SIGN_IN_FIRST = "This relay needs you to sign in first. Approve it in your signer app, then tap Create again."
        const val SIGN_IN_REFUSED = "The relay turned down the sign-in."
        const val CANCELLED = "Cancelled."
        /** How long a Create waits for the signer to approve the sign-in. */
        const val SIGN_IN_WAIT_MS = 60_000L
    }
}
