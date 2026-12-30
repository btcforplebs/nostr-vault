package com.nostrvault.service.feedback

import com.nostrvault.service.DMMessage
import com.nostrvault.service.DMSendState

/**
 * What was typed into Settings › Send feedback, and the one private message it
 * becomes. Every question may stay empty; one answer is enough to send.
 * Twin: FeedbackForm.swift (same questions, words and recipient).
 */
data class FeedbackForm(
    /** The app version and device type, shown on the form word for word. */
    val device: String,
    val answers: Map<Question, String> = emptyMap(),
    /** Off leaves [device] out of the message. */
    val addsDevice: Boolean = true,
) {
    enum class Question(val words: String) {
        TRIED("What did you try, and on which device?"),
        WORKED("What worked well?"),
        BROKE("What broke or felt wrong? Which step?"),
        CONFUSING("What felt slow or confusing?"),
        NEXT("One thing you'd want next."),
    }

    fun answer(question: Question): String = answers[question].orEmpty().trim()

    val isAnswered: Boolean get() = Question.entries.any { answer(it).isNotEmpty() }

    /** The answered questions in order, then the device line. Nothing that isn't on the form is ever added. Null with no answer. */
    val message: String?
        get() {
            if (!isAnswered) return null
            val parts = Question.entries.filter { answer(it).isNotEmpty() }.map { "${it.words}\n${answer(it)}" }
            return (listOf("Nostr Vault feedback") + parts + listOfNotNull(device.takeIf { addsDevice })).joinToString("\n\n")
        }

    companion object {
        /**
         * The Nostr Vault account (npub1fa05cayzx9xze32d2nhxnp7vhf42mkvpf9zr8xa9keq35tlrps5q7k0z97).
         * Not the developer's own npub that Settings shows for abuse reports.
         */
        const val RECIPIENT = "4f5f4c7482314c2cc54d54ee6987ccba6aadd9814944339ba5b6411a2fe30c28"

        /** "Nostr Vault 3.5.4 (182), Android phone" */
        fun deviceLine(version: String, build: Int, device: String): String = "Nostr Vault $version ($build), $device"
    }
}

/** How far a feedback message got, read from its bubble in Messages. */
sealed interface FeedbackProgress {
    data object Idle : FeedbackProgress

    /** Being signed. It can still come back, so the form must stay open. */
    data object Signing : FeedbackProgress

    /** In Messages, waiting for one of their relays to take it. */
    data object Sending : FeedbackProgress
    data object Sent : FeedbackProgress
    data class Failed(val why: String) : FeedbackProgress

    val isBusy: Boolean get() = this == Signing || this == Sending

    companion object {
        const val UNKNOWN = "It's no longer in Messages, so we can't tell if it was sent."

        /**
         * [messages] is the chat the message [id] was put in. The bubble keeps its id
         * when your own relay's copy arrives, so one that is gone says nothing about delivery.
         */
        fun of(id: String, messages: List<DMMessage>): FeedbackProgress {
            val message = messages.firstOrNull { it.id == id } ?: return Failed(UNKNOWN)
            return when (message.sendState) {
                DMSendState.SENDING -> Sending
                DMSendState.FAILED -> Failed(message.failure ?: "It didn't go out.")
                null -> Sent
            }
        }
    }
}
