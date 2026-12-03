package com.nostrvault.service.groups

import com.nostrvault.data.model.MessageReaction
import com.nostrvault.data.model.MessageReactions
import com.nostrvault.data.model.groups.GroupFrames
import com.nostrvault.data.model.groups.GroupMessage
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupSend
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * Reacting to a group message (NIP-25 kind 7 with the group's `h`) and taking it back (kind 5),
 * signed as the account the action started under (GroupSending.sign). A reaction shows on the
 * bubble once the relay takes it, and is dropped if it refuses: a group relay may not accept
 * kind 7. Runs on [GroupService.main]. Apple twin: GroupService+Sending.swift.
 */
class GroupReacting internal constructor(private val g: GroupService) {
    /** What to do when the relay takes event id: add or remove a reaction locally. */
    internal class Pending(val ref: GroupRef, val onTaken: () -> Unit)
    internal val pending = HashMap<String, Pending>()

    /** Reacts to [message] with [content]. Null when it went out, else why not. */
    suspend fun react(ref: GroupRef, message: GroupMessage, content: String, emojiTag: List<String>? = null): String? {
        if (!g.sending.canSign) return GroupSending.READ_ONLY
        val gen = g.generation
        val signed = g.sending.sign(MessageReactions.KIND, content, reactionTagsFor(ref, message, emojiTag)) ?: return GroupSending.NOT_SIGNED
        if (gen != g.generation) return GroupService.ACCOUNT_CHANGED
        val ev = signed.event
        val reaction = MessageReactions.from(ev.kind, ev.id, ev.pubkey, ev.content, ev.tags, ev.createdAt) ?: return GroupSending.NOT_SIGNED
        return send(ref, signed) { change(ref) { MessageReactions.add(it, reaction) } }
    }

    /** Takes back your [reaction]. Null when it went out, else why not. */
    suspend fun remove(ref: GroupRef, reaction: MessageReaction): String? {
        if (!g.sending.canSign) return GroupSending.READ_ONLY
        if (reaction.pubkey != g.account) return null
        val gen = g.generation
        val tags = listOf(listOf("h", ref.groupId), listOf("e", reaction.id), listOf("k", MessageReactions.KIND.toString()))
        val signed = g.sending.sign(DELETE_KIND, "", tags) ?: return GroupSending.NOT_SIGNED
        if (gen != g.generation) return GroupService.ACCOUNT_CHANGED
        return send(ref, signed) { change(ref) { MessageReactions.remove(it, reaction.pubkey, listOf(reaction.id)) } }
    }

    private fun send(ref: GroupRef, signed: GroupSending.Signed, onTaken: () -> Unit): String? {
        val id = signed.event.id
        pending[id] = Pending(ref, onTaken)
        if (!g.socket(ref.relayUrl).publish(signed.frame)) {
            pending.remove(id)
            return "No connection to the group's relay."
        }
        val gen = g.generation
        g.scope.launch {
            delay(GroupSend.DEADLINE_MS)
            if (gen == g.generation && pending.remove(id) != null) g.sockets[ref.relayUrl]?.withdraw(signed.frame, id)
        }
        return null
    }

    /** The relay's OK for one of ours: taken (or already had it) applies it; anything else drops it. */
    internal fun answered(answer: GroupFrames.Answer.Ok, socket: GroupSocket, willResend: Boolean) {
        val p = pending[answer.eventId] ?: return
        if (p.ref.relayUrl != socket.url) return
        val taken = answer.accepted || answer.message.lowercase().startsWith("duplicate:")
        // auth-required: the socket signs in and sends it again; wait for that answer.
        if (!taken && GroupFrames.isAuthRequired(answer.message) && willResend) return
        pending.remove(answer.eventId)
        if (taken) p.onTaken() else GroupService.log("group reaction refused: ${answer.message}")
    }

    private fun change(ref: GroupRef, edit: (List<MessageReaction>) -> List<MessageReaction>) =
        g.update(ref) { s -> edit(s.reactions).let { if (it === s.reactions) s else s.copy(reactions = it) } }

    companion object {
        const val DELETE_KIND = 5

        /** Tags for a reaction to [message]: its group, the message, its author and its kind (NIP-25). */
        fun reactionTagsFor(ref: GroupRef, message: GroupMessage, emojiTag: List<String>?): List<List<String>> =
            listOf(listOf("h", ref.groupId), listOf("e", message.id), listOf("p", message.senderPubkey), listOf("k", message.kind.toString())) +
                listOfNotNull(emojiTag)
    }
}
