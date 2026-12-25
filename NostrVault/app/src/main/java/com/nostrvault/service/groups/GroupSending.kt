package com.nostrvault.service.groups

import com.nostrvault.data.model.groups.GroupFrames
import com.nostrvault.data.model.groups.GroupJoin
import com.nostrvault.data.model.groups.GroupKinds
import com.nostrvault.data.model.groups.GroupList10009
import com.nostrvault.data.model.groups.GroupMessage
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupSend
import com.nostrvault.data.model.groups.GroupWireEvent
import com.nostrvault.service.EventPublisher
import com.nostrvault.service.isReadOnlyAccount
import kotlinx.coroutines.CancellableContinuation
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.async
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlin.coroutines.resume

/**
 * Sending to a group: chat messages, joins and leaves. Each is signed as the
 * account the action started under (`lockPostingAccount()`), and refused if
 * that account is gone by the time the signer answers. Each ends in a state
 * you can see: sent, or failed with the relay's reason, no connection, or no
 * answer in time. Never a bubble that just stays there.
 *
 * A send, join or leave that ends failed is withdrawn from its socket (the
 * outbox and the NIP-42 resend list), so a later sign-in can't send it behind
 * the user's back (Tron's must-fix on Apple #2940).
 *
 * Runs on [GroupService.main] like the rest of the service. Apple twin:
 * Services/Groups/GroupService+Sending.swift.
 */
class GroupSending internal constructor(private val g: GroupService) {
    internal class PendingJoin(
        val ref: GroupRef,
        val machine: GroupJoin,
        val frame: String,
        val continuation: CancellableContinuation<GroupJoin.State>,
    )

    internal class PendingLeave(
        val ref: GroupRef,
        val machine: GroupSend,
        val frame: String,
        val continuation: CancellableContinuation<GroupSend.State>,
    )

    /** An event signed for a group, and its EVENT frame. */
    internal data class Signed(val event: GroupWireEvent, val frame: String)

    /** Signs as the locked account; null if the signer declined or the account changed. Seam for tests. */
    internal var signer: suspend (kind: Int, content: String, tags: List<List<String>>) -> Signed? = ::signWithNostr
    internal var canSignNow: () -> Boolean = { g.nostrService?.isReadOnlyAccount() == false }

    val canSign: Boolean get() = g.account.isNotEmpty() && canSignNow()

    // ── Chat ─────────────────────────────────────────────────────────────

    /**
     * Signs and sends a chat message. Null when it went out (its bubble is in `outgoing`); otherwise why not.
     * [writtenAs]: the account it was written on; refused when that isn't the active one.
     */
    suspend fun send(
        text: String,
        ref: GroupRef,
        mentions: List<String> = emptyList(),
        extraTags: List<List<String>> = emptyList(),
        writtenAs: String? = null,
    ): String? = withContext(g.main) {
        if (writtenAs != null && writtenAs != g.account) return@withContext GroupService.ACCOUNT_CHANGED
        val body = text.trim()
        if (body.isEmpty()) return@withContext null
        if (!canSign) return@withContext READ_ONLY
        if (g.entries.value.none { it.ref == ref }) return@withContext "You're not in this group."
        val gen = g.generation
        val signed = sign(GroupKinds.CHAT, body, GroupFrames.chatTags(ref, mentions) + extraTags) ?: return@withContext NOT_SIGNED
        if (gen != g.generation) return@withContext GroupService.ACCOUNT_CHANGED
        val id = signed.event.id
        g._outgoing.value = g._outgoing.value +
            (id to GroupService.Outgoing(id, ref, body, signed.event.createdAt, signed.frame, GroupSend.State.Sending, extraTags))
        transmit(id)
        null
    }

    /** Sends a failed message again: the same signed event, so a relay that has it answers `duplicate:` (= sent). */
    fun retry(id: String) {
        val item = g._outgoing.value[id] ?: return
        if (item.state !is GroupSend.State.Failed) return
        g._outgoing.value = g._outgoing.value + (id to item.copy(state = GroupSend.State.Sending))
        transmit(id)
    }

    /** Drops a failed message from the chat. */
    fun discard(id: String) {
        val item = g._outgoing.value[id] ?: return
        if (item.state is GroupSend.State.Failed) g._outgoing.value = g._outgoing.value - id
    }

    private fun transmit(id: String) {
        val item = g._outgoing.value[id] ?: return
        val machine = GroupSend(id)
        if (!g.socket(item.ref.relayUrl).publish(item.frame)) {
            settle(id, machine.disconnected())
            return
        }
        g.machines[id] = machine
        val attempt = (g.sendAttempts[id] ?: 0) + 1
        g.sendAttempts[id] = attempt
        val gen = g.generation
        g.scope.launch {
            delay(GroupSend.DEADLINE_MS)
            // Only this attempt's deadline: a retry has its own.
            if (gen != g.generation || g.sendAttempts[id] != attempt) return@launch
            settle(id, g.machines[id]?.expire())
        }
    }

    private fun settle(id: String, state: GroupSend.State?) {
        val item = g._outgoing.value[id] ?: return
        when (state) {
            GroupSend.State.Sent -> {
                val event = GroupWireEvent.of(id, g.account, item.createdAt, GroupKinds.CHAT, GroupFrames.chatTags(item.ref) + item.extraTags, item.text)
                // In the chat now, whether or not the relay echoes it back.
                GroupMessage.from(event, item.ref, g.account)?.let { g.insert(item.ref, it) }
                g._outgoing.value = g._outgoing.value - id
                g.machines.remove(id)
                g.sendAttempts.remove(id)
            }
            is GroupSend.State.Failed -> {
                // Failed is final for this attempt: it must not go out later
                // (outbox, or a sign-in resend). Try again sends it anew.
                g.sockets[item.ref.relayUrl]?.withdraw(item.frame, id)
                g._outgoing.value = g._outgoing.value + (id to item.copy(state = state))
                g.machines.remove(id)
            }
            else -> Unit
        }
    }

    // ── Join ─────────────────────────────────────────────────────────────

    /**
     * Asks [ref]'s relay to let us in (kind 9021, with [code] if given), and
     * waits until it both takes the request and adds us. Only then is the
     * group added to the rows. A refusal returns the relay's reason and saves nothing.
     */
    /**
     * Runs on the service's scope, so a caller that goes away (the sheet
     * closed) can't skip the cleanup at the end: the relay leaves the sign-in
     * list, the watch closes and a late "you're in" is still saved (Tron,
     * #2946 should-fix 2).
     */
    suspend fun join(ref: GroupRef, code: String?): GroupJoin.State =
        g.scope.async(g.main) { joinNow(ref, code) }.await()

    private suspend fun joinNow(ref: GroupRef, code: String?): GroupJoin.State {
        if (!canSign) return GroupJoin.State.Failed(READ_ONLY)
        // Always ask, even for a row we have: the saved list can be ahead of
        // the relay. A member gets `duplicate:`.
        val gen = g.generation
        g.joiningRelays[ref.relayUrl] = (g.joiningRelays[ref.relayUrl] ?: 0) + 1
        g.updateRelayKeys()
        g.watch(ref, content = false)
        val watchId = g.subId("gj")
        g.subscriptions[watchId] = GroupService.Sub(ref, GroupService.SubRole.JOIN_WATCH)
        g.socket(ref.relayUrl).subscribe(watchId, listOf(
            GroupFrames.membershipFilter(ref, g.account, System.currentTimeMillis() / 1000 - 30),
        ))

        val signed = sign(GroupKinds.JOIN_REQUEST, "", GroupFrames.joinTags(ref, code))
        val result: GroupJoin.State = when {
            gen != g.generation -> GroupJoin.State.Failed(GroupService.ACCOUNT_CHANGED)
            signed == null -> GroupJoin.State.Failed(NOT_SIGNED)
            else -> suspendCancellableCoroutine { cont ->
                val id = signed.event.id
                g.pendingJoins[id] = PendingJoin(ref, GroupJoin(id), signed.frame, cont)
                if (!g.socket(ref.relayUrl).publish(signed.frame)) {
                    finishJoin(id) { it.disconnected() }
                    return@suspendCancellableCoroutine
                }
                g.scope.launch {
                    delay(GroupJoin.DEADLINE_MS)
                    if (gen != g.generation) return@launch
                    // Taken but not approved yet (a closed group, Logen 12-04): kept as a request,
                    // not a failure, when the relay named its key; only then can its 9000 or 39002
                    // turn the request into the group later.
                    val p = g.pendingJoins[id]
                    if (p != null && p.machine.state == GroupJoin.State.Requested && !g.relayKey(ref.relayUrl).isNullOrEmpty()) {
                        g.pendingJoins.remove(id)
                        if (p.continuation.isActive) p.continuation.resume(GroupJoin.State.Requested)
                    } else finishJoin(id) { it.expire() }
                }
            }
        }
        if (gen != g.generation) return result
        g.sockets[ref.relayUrl]?.unsubscribe(watchId)
        g.subscriptions.remove(watchId)
        val left = (g.joiningRelays[ref.relayUrl] ?: 1) - 1
        if (left <= 0) g.joiningRelays.remove(ref.relayUrl) else g.joiningRelays[ref.relayUrl] = left
        var store = g.store()
        if (result == GroupJoin.State.Requested) {
            g.requests.add(ref, g.states.value[ref]?.info?.name, signed?.event?.createdAt ?: (System.currentTimeMillis() / 1000))
        }
        if (result == GroupJoin.State.Joined) {
            g.requests.drop(ref)
            store = store.joined(GroupList10009.Entry(ref, g.states.value[ref]?.info?.name), g.allowLoopback)
            g.save(store)
            g.reopen(ref)
            g.listChanged()
        }
        g.apply(store.shown(g.allowLoopback))
        return result
    }

    /** The relay added us (a 9000 naming us, or a 39002 listing us). */
    internal fun confirmJoins(event: GroupWireEvent, ref: GroupRef) {
        if (!GroupFrames.confirmsMember(event, ref, g.account)) return
        g.pendingJoins.filterValues { it.ref == ref }.keys.forEach { id -> finishJoin(id) { it.memberConfirmed() } }
    }

    /** Feeds the join [id] one step; resumes its caller once it is decided. */
    private fun finishJoin(id: String, step: (GroupJoin) -> GroupJoin.State?) {
        val p = g.pendingJoins[id] ?: return
        val next = step(p.machine)
        if (next != GroupJoin.State.Joined && next !is GroupJoin.State.Failed) return
        g.pendingJoins.remove(id)
        // A failed join must not reach the relay later (it would add us).
        if (next is GroupJoin.State.Failed) g.sockets[p.ref.relayUrl]?.withdraw(p.frame, id)
        if (p.continuation.isActive) p.continuation.resume(next)
    }

    // ── Leave ────────────────────────────────────────────────────────────

    /**
     * Sends a kind 9022 and, once the relay takes it, removes the row. A
     * refusal returns the reason and keeps the row ([forget] removes it anyway).
     */
    suspend fun leave(ref: GroupRef): GroupSend.State =
        // On the service's scope like [join]: a leave the relay takes removes the row even if the screen closed.
        g.scope.async(g.main) { leaveNow(ref) { forget(ref) } }.await()

    /**
     * Takes back a request waiting for an admin (kind 9022, as a leave). Sent:
     * the request goes. Refused: it stays and the reason comes back
     * ([GroupRequests.forget] removes it here only).
     */
    suspend fun cancelRequest(ref: GroupRef): GroupSend.State =
        g.scope.async(g.main) {
            if (!g.requests.isRequested(ref)) GroupSend.State.Sent
            else leaveNow(ref) { g.requests.forget(ref) }
        }.await()

    private suspend fun leaveNow(ref: GroupRef, onSent: () -> Unit): GroupSend.State {
        if (!canSign) return GroupSend.State.Failed(READ_ONLY)
        val gen = g.generation
        val signed = sign(GroupKinds.LEAVE_REQUEST, "", GroupFrames.leaveTags(ref))
        if (gen != g.generation) return GroupSend.State.Failed(GroupService.ACCOUNT_CHANGED)
        if (signed == null) return GroupSend.State.Failed(NOT_SIGNED)
        val result: GroupSend.State = suspendCancellableCoroutine { cont ->
            val id = signed.event.id
            g.pendingLeaves[id] = PendingLeave(ref, GroupSend(id), signed.frame, cont)
            if (!g.socket(ref.relayUrl).publish(signed.frame)) {
                finishLeave(id) { it.disconnected() }
                return@suspendCancellableCoroutine
            }
            g.scope.launch {
                delay(GroupSend.DEADLINE_MS)
                if (gen == g.generation) finishLeave(id) { it.expire() }
            }
        }
        if (gen == g.generation && result == GroupSend.State.Sent) onSent()
        return result
    }

    private fun finishLeave(id: String, step: (GroupSend) -> GroupSend.State?) {
        val p = g.pendingLeaves[id] ?: return
        val next = step(p.machine) ?: return
        if (next == GroupSend.State.Sending) return
        g.pendingLeaves.remove(id)
        // A failed leave must not reach the relay later (it would take us out, row kept).
        if (next is GroupSend.State.Failed) g.sockets[p.ref.relayUrl]?.withdraw(p.frame, id)
        if (p.continuation.isActive) p.continuation.resume(next)
    }

    /** Removes the row on this device without asking the relay. */
    fun forget(ref: GroupRef) {
        val store = g.store().left(ref, g.allowLoopback)
        g.save(store)
        g._outgoing.value = g._outgoing.value.filterValues { it.ref != ref }
        g.apply(store.shown(g.allowLoopback))
        g.listChanged()
    }

    // ── Answers and signing ──────────────────────────────────────────────

    /** An OK for one of our sends, joins or leaves. `auth-required:` waits only while the socket signs in to resend it. */
    internal fun answered(answer: GroupFrames.Answer.Ok, socket: GroupSocket) {
        val id = answer.eventId
        val resend = socket.awaitsAuthRetry(id)
        // Only the relay the event went to answers for it.
        val from = g.pendingJoins[id]?.ref ?: g.pendingLeaves[id]?.ref ?: g._outgoing.value[id]?.ref
        if (from != null && from.relayUrl != socket.url) return
        when {
            id in g.pendingJoins -> finishJoin(id) { it.record(answer, resend) }
            id in g.pendingLeaves -> finishLeave(id) { it.record(answer, resend) }
            id in g.machines -> settle(id, g.machines[id]?.record(answer, resend))
            id in g.reacting.pending -> g.reacting.answered(answer, socket, resend)
            id in g.admin.pending -> g.admin.answered(answer, socket, resend)
        }
    }

    /** Ends every join and leave in progress (account switch). */
    internal fun cancelAll(why: String) {
        g.pendingJoins.values.forEach { if (it.continuation.isActive) it.continuation.resume(GroupJoin.State.Failed(why)) }
        g.pendingLeaves.values.forEach { if (it.continuation.isActive) it.continuation.resume(GroupSend.State.Failed(why)) }
        g.pendingJoins.clear()
        g.pendingLeaves.clear()
        g.reacting.pending.clear()
        g.admin.cancelAll(why)
    }

    internal suspend fun sign(kind: Int, content: String, tags: List<List<String>>): Signed? {
        val me = g.account
        val signed = try {
            signer(kind, content, tags)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            GroupService.log("group kind $kind not signed: ${e.message}")
            null
        } ?: return null
        val ev = signed.event
        // Signed as the account the action started under, and exactly what we asked for.
        if (me != g.account || ev.pubkey != me || ev.kind != kind || ev.tags != tags || ev.content != content) return null
        return signed
    }

    private suspend fun signWithNostr(kind: Int, content: String, tags: List<List<String>>): Signed? {
        val ns = g.nostrService ?: return null
        val lock = ns.lockPostingAccount()
        if (lock.hex != g.account) return null
        val event = ns.signEventAsync(kind = kind, content = content, tags = tags, lockedTo = lock) ?: return null
        ns.requireStillPostingAs(lock, event.pubkey)
        val json = EventPublisher.serializeSignedEvent(event)
        if (!g.verify(json)) return null
        val obj = Json.parseToJsonElement(json) as? kotlinx.serialization.json.JsonObject ?: return null
        val wire = GroupWireEvent.fromJson(obj) ?: return null
        return Signed(wire, "[\"EVENT\",$json]")
    }

    companion object {
        const val READ_ONLY = "This account can't sign, so it can only read groups."
        const val NOT_SIGNED = "Not signed."
    }
}
