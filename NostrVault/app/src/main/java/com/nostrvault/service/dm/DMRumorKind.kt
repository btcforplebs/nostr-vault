package com.nostrvault.service

/**
 * What an opened NIP-17 rumor is, by its kind. Only a kind 14 message and a kind 15 file message
 * are bubbles. A kind 7 is a reaction to a message (NIP-17 allows it inside a seal), never a bubble
 * of its own: filing one as a message showed another client's reaction as a "+" bubble. A kind 5
 * takes back its author's reaction (DMServiceReactions). Any other
 * kind is something this app doesn't show in a chat, so it is dropped.
 */
enum class DMRumorKind {
    MESSAGE, FILE, REACTION, DELETION, OTHER;

    val isBubble: Boolean get() = this == MESSAGE || this == FILE

    companion object {
        fun of(kind: Int?): DMRumorKind = when (kind) {
            14 -> MESSAGE
            15 -> FILE
            7 -> REACTION
            5 -> DELETION
            else -> OTHER
        }
    }
}
