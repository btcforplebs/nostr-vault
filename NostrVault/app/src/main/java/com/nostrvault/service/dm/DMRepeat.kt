package com.nostrvault.service

/**
 * The same message in more than one gift wrap. A sender may wrap it once per
 * relay, or again when a relay was slow or refused it: every wrap has its own
 * id, while the message inside keeps one ([DMMessage.rumorId], worked out here,
 * never the one it claims). By wrap id alone each copy became another bubble,
 * another unread and another alert. iOS: DMRepeat.swift.
 */
internal object DMRepeat {
    /** Wraps remembered per message. Past that the newest stay: a forgotten one is only opened again. */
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
        val wraps = (first.otherWraps + repeat.id + repeat.otherWraps).distinct().filter { it != first.id }.takeLast(MAX_WRAPS)
        if (wraps == first.otherWraps) return chat
        return chat.copy(messages = chat.messages.toMutableList().also { it[index] = first.copy(otherWraps = wraps) })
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
