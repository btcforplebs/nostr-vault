package com.nostrvault.service

/**
 * The same message in more than one gift wrap. A sender may wrap it once per
 * relay, or again when a relay was slow or refused it: every wrap has its own
 * id, while the message inside keeps one ([DMMessage.rumorId], worked out here,
 * never the one it claims). By wrap id alone each copy became another bubble,
 * another unread and another alert. iOS: DMRepeat.swift.
 */
internal object DMRepeat {
    /**
     * Wraps remembered per message, or as many as [withoutSavedCopies] put there. Past that the newest
     * stay: a forgotten one is only opened again.
     */
    private const val MAX_WRAPS = 50

    /**
     * Where [message] already is in [messages], or -1. Never by its words: two
     * "ok"s are two messages. One you are sending now is always new, even in the
     * same second as the last. NIP-04 has no inner id, so it is never a repeat.
     */
    fun indexIn(messages: List<DMMessage>, message: DMMessage): Int {
        val inner = message.rumorId ?: return -1
        if (message.sendState != null) return -1
        return messages.indexOfFirst { it.rumorId == inner }
    }

    /** This chat, with the wraps [repeat] came in remembered at [index], so no later start opens them again. */
    fun remember(chat: DMConversation, index: Int, repeat: DMMessage): DMConversation {
        val first = chat.messages[index]
        val wraps = (first.otherWraps + repeat.id + repeat.otherWraps).distinct().filter { it != first.id }.takeLast(maxOf(MAX_WRAPS, first.otherWraps.size))
        if (wraps == first.otherWraps) return chat
        return chat.copy(messages = chat.messages.toMutableList().also { it[index] = first.copy(otherWraps = wraps) })
    }

    /**
     * This chat without the extra copies older builds saved, or this same one when it has none. A copy goes
     * only when another message here has the same computed id, writer and time; everything else stays as it
     * is: NIP-04, messages without that id, one still sending or not sent, and every bubble sent from this
     * phone. The one that stays keeps its place and remembers the wraps of the others, so none is opened
     * again.
     */
    fun withoutSavedCopies(chat: DMConversation): DMConversation {
        val same = chat.messages.withIndex().filter { (_, m) -> m.hasCertainId() }
            .groupBy { (_, m) -> Triple(m.rumorId, m.senderPubkey, m.timestamp) }.values.filter { it.size > 1 }
        val kept = HashMap<Int, DMMessage>()
        val gone = HashSet<Int>()
        for (copies in same) {
            val stays = copies.firstOrNull { it.value.selfWrapId != null } ?: copies.first()
            val extra = copies.filter { it.index != stays.index && it.value.selfWrapId == null }
            if (extra.isEmpty()) continue
            val message = stays.value
            kept[stays.index] = message.copy(
                otherWraps = (message.otherWraps + extra.flatMap { it.value.otherWraps + it.value.id }).distinct() -
                    setOfNotNull(message.id, message.selfWrapId),
                replyTo = message.replyTo ?: extra.firstNotNullOfOrNull { it.value.replyTo },
                emoji = message.emoji.ifEmpty { extra.firstOrNull { it.value.emoji.isNotEmpty() }?.value?.emoji.orEmpty() },
            )
            extra.forEach { gone += it.index }
        }
        if (gone.isEmpty()) return chat
        return chat.copy(
            messages = chat.messages.mapIndexedNotNull { i, m -> if (i in gone) null else kept[i] ?: m },
            unreadCount = unreadWithout(chat, gone, same.map { copies -> copies.map { it.index } }),
        )
    }

    private fun DMMessage.hasCertainId() = !isNIP04 && sendState == null &&
        rumorId?.let { id -> id.length == 64 && id.all { it in '0'..'9' || it in 'a'..'f' } } == true

    /**
     * Only a number is saved, so the unread ones are the last that many you received. A message with a copy
     * before those was read already, and its late copy counted by mistake.
     */
    private fun unreadWithout(chat: DMConversation, gone: Set<Int>, same: List<List<Int>>): Int {
        if (chat.unreadCount <= 0) return chat.unreadCount
        val unread = chat.messages.indices.filter { !chat.messages[it].isFromMe }.takeLast(chat.unreadCount).toSet()
        val read = same.filter { copies -> copies.any { it in gone } && copies.any { it !in unread } }.flatten().toSet()
        val copies = same.filter { group -> group.any { it in gone } && group.all { it in unread } }.sumOf { group -> group.count { it in gone } }
        val left = unread.count { it !in read } - copies
        if (left > 0) return left
        // None left, but it may be another message that came late with an old date. Every wrap of an unread one was
        // counted, so any message in no more wraps than the count could be it: then the chat stays unread.
        val wraps = same.filter { group -> group.any { it in gone } }
        val repeated = wraps.flatten().toSet()
        val sure = chat.messages.indices.all { it in repeated || chat.messages[it].isFromMe } &&
            wraps.all { it.size > chat.unreadCount || chat.messages[it.first()].isFromMe }
        return if (sure) 0 else 1
    }
}

/**
 * Keeps an opened message where its alert looks for it ([DMService.openedMessage]). A repeat is there
 * too while the message is new and unread: the relay may leave the first wrap's alert out for its date,
 * and LocalNotificationService alerts once per message. Otherwise the repeat stays quiet.
 */
internal fun DMService.recordArrival(counterparty: String, message: DMMessage, chat: DMConversation?) {
    val first = chat?.messages?.firstOrNull { message.id in it.otherWraps }
    when {
        first == null -> recordOpened(counterparty, message)
        chat.unreadCount > 0 && first.id in openedMessages -> openedMessages[message.id] = counterparty to first
        else -> {
            if (quietRepeatWraps.size > DMService.MAX_SENT_SELF_WRAP_IDS) quietRepeatWraps.clear()
            quietRepeatWraps.add(message.id)
        }
    }
}
