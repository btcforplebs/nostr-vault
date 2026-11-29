package com.nostrvault.data.model

/**
 * When a DM may alert (Logen 2026-11-01). A gift wrap (kind 1059) names no
 * author until it is unlocked, and every DM you send also wraps a copy to
 * yourself, which reaches your other devices. So a gift wrap never alerts
 * before it is unlocked, however long that takes: it waits in
 * [PendingDMAlerts] until the inbox opens it with its usual decrypt, and is
 * then decided here. iOS: DMAlertGate in NotificationPolicy.swift.
 */
object DMAlertGate {
    /** What an unlocked DM does when it arrives. */
    enum class Arrival {
        /** A pill in the app, or a system notification behind it. */
        ALERT,
        /**
         * Into the conversation open on screen: no pill and no notification,
         * the message is already in front of you, only the DM sound
         * (Logen 2026-11-29).
         */
        PING,
        /** Nothing at all. */
        NONE,
    }

    /**
     * What an unlocked DM does: nothing when it is from any account on this
     * device (another device's self-copy, or one of your accounts writing
     * another), from a blocked person, or a Request from outside your Web of
     * Trust; a ping when it lands in the conversation already on screen;
     * otherwise an alert.
     */
    fun decide(
        sender: String,
        isFromMe: Boolean,
        ownAccounts: Set<String>,
        blocked: Set<String>,
        inInbox: Boolean,
        onScreen: Boolean,
    ): Arrival {
        if (isFromMe || sender.isEmpty() || ownAccounts.any { it.equals(sender, ignoreCase = true) }) return Arrival.NONE
        if (BlockedPeople.isBlocked(sender, blocked)) return Arrival.NONE
        if (!inInbox) return Arrival.NONE
        return if (onScreen) Arrival.PING else Arrival.ALERT
    }

    /** Whether an unlocked DM alerts (see [decide]). */
    fun alerts(
        sender: String,
        isFromMe: Boolean,
        ownAccounts: Set<String>,
        blocked: Set<String>,
        inInbox: Boolean,
        onScreen: Boolean,
    ): Boolean = decide(sender, isFromMe, ownAccounts, blocked, inInbox, onScreen) == Arrival.ALERT

    /**
     * Whether the open-thread ping may sound: the DM sound is on (phone
     * notifications, the account's DM switch and the events channel all
     * allow it), the phone's ringer is on (not silent or vibrate), and Do Not
     * Disturb / a Focus mode is not filtering interruptions.
     */
    fun pingSounds(dmSoundOn: Boolean, ringerNormal: Boolean, interruptionsAll: Boolean): Boolean =
        dmSoundOn && ringerNormal && interruptionsAll
}

/**
 * Gift-wrap alerts waiting for their DM to be unlocked, by wrap id. The oldest
 * go first past [limit]: a wrap that never opens (another account that is
 * never switched to, unreadable data) must not pile up. Thread-safe: markers
 * arrive on one thread and the inbox opens DMs on another.
 */
class PendingDMAlerts<T>(private val limit: Int = 256) {
    private val entries = LinkedHashMap<String, T>()

    val size: Int get() = synchronized(entries) { entries.size }

    fun add(id: String, value: T) = synchronized(entries) {
        if (entries.containsKey(id)) return@synchronized
        entries[id] = value
        while (entries.size > limit) entries.remove(entries.keys.first())
    }

    /** The entry for [id], removed, or null when none waits. */
    fun take(id: String): T? = synchronized(entries) { entries.remove(id) }
}
